# frozen_string_literal: true

require "abstract_unit"
require "controller/fake_models"

require "active_support/testing/ractors_assertions"

class FormHelperTest < ActionView::TestCase
  include RenderERBUtils

  tests ActionView::Helpers::FormHelper

  class WithActiveStorageRoutesControllers < ActionController::Base
    test_routes do
      post "/rails/active_storage/direct_uploads" => "active_storage/direct_uploads#create", as: :rails_direct_uploads
    end

    def url_options
      { host: "testtwo.host" }
    end
  end

  def form_for(*)
    @rendered = super
  end

  teardown do
    I18n.backend.reload!
  end

  setup do
    # Create "label" locale for testing I18n label helpers
    I18n.backend.store_translations "label",
      activemodel: {
        attributes: {
          post: {
            cost: "Total cost"
          },
          "post/language": {
            spanish: "Espanol"
          }
        }
      },
      helpers: {
        label: {
          post: {
            body: "Write entire text here",
            body_html: %{Write entire text <a href="/">here</a>},
            color: {
              red: "Rojo"
            },
            comments: {
              body: "Write body here"
            },
            published: {
              true: "Published",
              false: "Draft"
            }
          },
          tag: {
            value: "Tag"
          },
          post_delegate: {
            title: "Delegate model_name title"
          }
        }
      }

    # Create "submit" locale for testing I18n submit helpers
    I18n.backend.store_translations "submit",
      helpers: {
        submit: {
          create: "Create %{model}",
          update: "Confirm %{model} changes",
          submit: "Save changes",
          another_post: {
            update: "Update your %{model}"
          },
          "blog/post": {
            update: "Update your %{model}"
          }
        }
      }

    I18n.backend.store_translations "placeholder",
      activemodel: {
        attributes: {
          post: {
            cost: "Total cost"
          },
          "post/cost": {
            uk: "Pounds"
          }
        }
      },
      helpers: {
        placeholder: {
          post: {
            title: "What is this about?",
            written_on: {
              spanish: "Escrito en"
            },
            comments: {
              body: "Write body here"
            }
          },
          post_delegate: {
            title: "Delegate model_name title"
          },
          tag: {
            value: "Tag"
          }
        }
      }

    @post = Post.new
    @comment = Comment.new
    def @post.errors
      Class.new {
        def [](field); field == "author_name" ? ["can't be empty"] : [] end
        def empty?() false end
        def count() 1 end
        def full_messages() ["Author name can't be empty"] end
      }.new
    end
    def @post.to_key; [123]; end
    def @post.id; 0; end
    def @post.id_before_type_cast; "omg"; end
    def @post.id_came_from_user?; true; end
    def @post.to_param; "123"; end

    @post.persisted   = true
    @post.title       = "Hello World"
    @post.author_name = ""
    @post.body        = "Back to the hill and over it again!"
    @post.secret      = 1
    @post.written_on  = Date.new(2004, 6, 15)

    @post.comments = []
    @post.comments << @comment

    @post.tags = []
    @post.tags << Tag.new

    @post_delegator = PostDelegator.new

    @post_delegator.title = "Hello World"

    @car = Car.new("#000FFF")
    @controller.singleton_class.include Routes.url_helpers
  end

  RecordForm = Struct.new(:to_model, keyword_init: true)
  Routes = ActionDispatch::Routing::RouteSet.new
  Routes.draw do
    resources :posts do
      resources :comments
    end

    namespace :admin do
      resources :posts do
        resources :comments
      end
    end

    namespace(:cpk) do
      resources(:books)
    end

    get "/foo", to: "controller#action"
    root to: "main#index"
  end

  def _routes
    Routes
  end

  include Routes.url_helpers

  def url_for(object)
    @url_for_options = object

    if object.is_a?(Hash) && object[:use_route].blank? && object[:controller].blank?
      object[:controller] = "main"
      object[:action] = "index"
    end

    super
  end

  class FooTag < ActionView::Helpers::Tags::Base
    def initialize; end
  end

  def test_tags_base_child_without_render_method
    assert_raise(NotImplementedError) { FooTag.new.render }
  end

  def test_label
    assert_dom_equal('<label for="post_title">Title</label>', label("post", "title"))
    assert_dom_equal(
      '<label for="post_title">The title goes here</label>',
      label("post", "title", "The title goes here")
    )
    assert_dom_equal(
      '<label class="title_label" for="post_title">Title</label>',
      label("post", "title", nil, class: "title_label")
    )
    assert_dom_equal('<label for="post_secret">Secret?</label>', label("post", "secret?"))
  end

  def test_label_with_symbols
    assert_dom_equal('<label for="post_title">Title</label>', label(:post, :title))
    assert_dom_equal('<label for="post_secret">Secret?</label>', label(:post, :secret?))
  end

  def test_label_with_locales_strings
    I18n.with_locale :label do
      assert_dom_equal('<label for="post_body">Write entire text here</label>', label("post", "body"))
    end
  end

  def test_label_with_human_attribute_name
    I18n.with_locale :label do
      assert_dom_equal('<label for="post_cost">Total cost</label>', label(:post, :cost))
    end
  end

  def test_label_with_human_attribute_name_and_options
    I18n.with_locale :label do
      assert_dom_equal('<label for="post_language_spanish">Espanol</label>', label(:post, :language, value: "spanish"))
    end
  end

  def test_label_with_locales_symbols
    I18n.with_locale :label do
      assert_dom_equal('<label for="post_body">Write entire text here</label>', label(:post, :body))
    end
  end

  def test_label_with_locales_and_options
    I18n.with_locale :label do
      assert_dom_equal(
        '<label for="post_body" class="post_body">Write entire text here</label>',
        label(:post, :body, class: "post_body")
      )
    end
  end

  def test_label_with_locales_and_value
    I18n.with_locale :label do
      assert_dom_equal('<label for="post_color_red">Rojo</label>', label(:post, :color, value: "red"))
    end
  end

  def test_label_with_locales_and_nested_attributes
    I18n.with_locale :label do
      form_for(@post, html: { id: "create-post" }) do |f|
        f.fields_for(:comments) do |cf|
          concat cf.label(:body)
        end
      end

      expected = whole_form("/posts/123", "create-post", "edit_post", method: "patch") do
        '<label for="post_comments_attributes_0_body">Write body here</label>'
      end

      assert_dom_equal expected, @rendered
    end
  end

  def test_label_with_locales_fallback_and_nested_attributes
    I18n.with_locale :label do
      form_for(@post, html: { id: "create-post" }) do |f|
        f.fields_for(:tags) do |cf|
          concat cf.label(:value)
        end
      end

      expected = whole_form("/posts/123", "create-post", "edit_post", method: "patch") do
        '<label for="post_tags_attributes_0_value">Tag</label>'
      end

      assert_dom_equal expected, @rendered
    end
  end

  def test_label_with_non_active_record_object
    form_for(Struct.new(:name).new("ok"), as: "person", url: "/an", html: { id: "create-person" }) do |f|
      f.label(:name)
    end

    expected = whole_form("/an", "create-person", "new_person", method: "post") do
      '<label for="person_name">Name</label>'
    end

    assert_dom_equal expected, @rendered
  end

  def test_label_with_for_attribute_as_symbol
    assert_dom_equal('<label for="my_for">Title</label>', label(:post, :title, nil, for: "my_for"))
  end

  def test_label_with_for_attribute_as_string
    assert_dom_equal('<label for="my_for">Title</label>', label(:post, :title, nil, "for" => "my_for"))
  end

  def test_label_does_not_generate_for_attribute_when_given_nil
    assert_dom_equal("<label>Title</label>", label(:post, :title, for: nil))
  end

  def test_label_with_id_attribute_as_symbol
    assert_dom_equal(
      '<label for="post_title" id="my_id">Title</label>',
      label(:post, :title, nil, id: "my_id")
    )
  end

  def test_label_with_id_attribute_as_string
    assert_dom_equal(
      '<label for="post_title" id="my_id">Title</label>',
      label(:post, :title, nil, "id" => "my_id")
    )
  end

  def test_label_with_for_and_id_attributes_as_symbol
    assert_dom_equal(
      '<label for="my_for" id="my_id">Title</label>',
      label(:post, :title, nil, for: "my_for", id: "my_id")
    )
  end

  def test_label_with_for_and_id_attributes_as_string
    assert_dom_equal(
      '<label for="my_for" id="my_id">Title</label>',
      label(:post, :title, nil, "for" => "my_for", "id" => "my_id")
    )
  end

  def test_label_with_false_value
    I18n.with_locale :label do
      assert_dom_equal(
        %{<label for="post_published_false">Draft</label>},
        label(:post, :published, value: false)
      )
    end
  end

  def test_label_for_radio_buttons_with_value
    assert_dom_equal(
      '<label for="post_title_great_title">The title goes here</label>',
      label("post", "title", "The title goes here", value: "great_title")
    )
    assert_dom_equal(
      '<label for="post_title_great_title">The title goes here</label>',
      label("post", "title", "The title goes here", value: "great title")
    )
  end

  def test_label_with_block
    assert_dom_equal(
      '<label for="post_title">The title, please:</label>',
      label(:post, :title) { "The title, please:" }
    )
  end

  def test_label_with_block_and_html
    assert_dom_equal(
      '<label for="post_terms">Accept <a href="/terms">Terms</a>.</label>',
      label(:post, :terms) { raw('Accept <a href="/terms">Terms</a>.') }
    )
  end

  def test_label_with_block_and_options
    assert_dom_equal(
      '<label for="my_for">The title, please:</label>',
      label(:post, :title, "for" => "my_for") { "The title, please:" }
    )
  end

  def test_label_with_block_and_builder
    I18n.with_locale :label do
      assert_dom_equal(
        '<label for="post_body"><b>Write entire text here</b></label>',
        label(:post, :body) { |b| raw("<b>#{b.translation}</b>") }
      )
    end
  end

  def test_label_with_block_in_erb
    assert_dom_equal(
      %{<label for="post_message">\n  Message\n  <input id="post_message" name="post[message]" type="text" />\n</label>},
      view.render("test/label_with_block")
    )
  end

  def test_label_with_to_model
    assert_dom_equal(
      %{<label for="post_delegator_title">Delegate Title</label>},
      label(:post_delegator, :title)
    )
  end

  def test_label_with_to_model_and_overridden_model_name
    I18n.with_locale :label do
      assert_dom_equal(
        %{<label for="post_delegator_title">Delegate model_name title</label>},
        label(:post_delegator, :title)
      )
    end
  end

  def test_text_field_placeholder_without_locales
    I18n.with_locale :placeholder do
      assert_dom_equal('<input id="post_body" name="post[body]" placeholder="Body" type="text" value="Back to the hill and over it again!" />', text_field(:post, :body, placeholder: true))
    end
  end

  def test_text_field_placeholder_with_locales
    I18n.with_locale :placeholder do
      assert_dom_equal('<input id="post_title" name="post[title]" placeholder="What is this about?" type="text" value="Hello World" />', text_field(:post, :title, placeholder: true))
    end
  end

  def test_text_field_placeholder_with_locales_and_to_model
    I18n.with_locale :placeholder do
      assert_dom_equal(
        '<input id="post_delegator_title" name="post_delegator[title]" placeholder="Delegate model_name title" type="text" value="Hello World" />',
        text_field(:post_delegator, :title, placeholder: true)
      )
    end
  end

  def test_text_field_placeholder_with_human_attribute_name
    I18n.with_locale :placeholder do
      assert_dom_equal('<input id="post_cost" name="post[cost]" placeholder="Total cost" type="text" />', text_field(:post, :cost, placeholder: true))
    end
  end

  def test_text_field_placeholder_with_human_attribute_name_and_to_model
    assert_dom_equal(
      '<input id="post_delegator_title" name="post_delegator[title]" placeholder="Delegate Title" type="text" value="Hello World" />',
      text_field(:post_delegator, :title, placeholder: true)
    )
  end

  def test_text_field_placeholder_with_string_value
    I18n.with_locale :placeholder do
      assert_dom_equal('<input id="post_cost" name="post[cost]" placeholder="HOW MUCH?" type="text" />', text_field(:post, :cost, placeholder: "HOW MUCH?"))
    end
  end

  def test_text_field_placeholder_with_human_attribute_name_and_value
    I18n.with_locale :placeholder do
      assert_dom_equal('<input id="post_cost" name="post[cost]" placeholder="Pounds" type="text" />', text_field(:post, :cost, placeholder: :uk))
    end
  end

  def test_text_field_placeholder_with_locales_and_value
    I18n.with_locale :placeholder do
      assert_dom_equal('<input id="post_written_on" name="post[written_on]" placeholder="Escrito en" type="text" value="2004-06-15" />', text_field(:post, :written_on, placeholder: :spanish))
    end
  end

  def test_text_field_placeholder_with_locales_and_nested_attributes
    I18n.with_locale :placeholder do
      form_for(@post, html: { id: "create-post" }) do |f|
        f.fields_for(:comments) do |cf|
          concat cf.text_field(:body, placeholder: true)
        end
      end

      expected = whole_form("/posts/123", "create-post", "edit_post", method: "patch") do
        '<input id="post_comments_attributes_0_body" name="post[comments_attributes][0][body]" placeholder="Write body here" type="text" />'
      end

      assert_dom_equal expected, @rendered
    end
  end

  def test_text_field_placeholder_with_locales_fallback_and_nested_attributes
    I18n.with_locale :placeholder do
      form_for(@post, html: { id: "create-post" }) do |f|
        f.fields_for(:tags) do |cf|
          concat cf.text_field(:value, placeholder: true)
        end
      end

      expected = whole_form("/posts/123", "create-post", "edit_post", method: "patch") do
        '<input id="post_tags_attributes_0_value" name="post[tags_attributes][0][value]" placeholder="Tag" type="text" value="new tag" />'
      end

      assert_dom_equal expected, @rendered
    end
  end

  def test_text_field
    assert_dom_equal(
      '<input id="post_title" name="post[title]" type="text" value="Hello World" />',
      text_field("post", "title")
    )
    assert_dom_equal(
      '<input id="post_title" name="post[title]" type="password" />',
      password_field("post", "title")
    )
    assert_dom_equal(
      '<input id="post_title" name="post[title]" type="password" value="Hello World" />',
      password_field("post", "title", value: @post.title)
    )
    assert_dom_equal(
      '<input id="person_name" name="person[name]" type="password" />',
      password_field("person", "name")
    )
  end

  def test_text_field_with_escapes
    @post.title = "<b>Hello World</b>"
    assert_dom_equal(
      '<input id="post_title" name="post[title]" type="text" value="&lt;b&gt;Hello World&lt;/b&gt;" />',
      text_field("post", "title")
    )
  end

  def test_text_field_with_html_entities
    @post.title = "The HTML Entity for & is &amp;"
    assert_dom_equal(
      '<input id="post_title" name="post[title]" type="text" value="The HTML Entity for &amp; is &amp;amp;" />',
      text_field("post", "title")
    )
  end

  def test_text_field_with_options
    expected = '<input id="post_title" name="post[title]" size="35" type="text" value="Hello World" />'
    assert_dom_equal expected, text_field("post", "title", "size" => 35)
    assert_dom_equal expected, text_field("post", "title", size: 35)
  end

  def test_text_field_assuming_size
    expected = '<input id="post_title" maxlength="35" name="post[title]" size="35" type="text" value="Hello World" />'
    assert_dom_equal expected, text_field("post", "title", "maxlength" => 35)
    assert_dom_equal expected, text_field("post", "title", maxlength: 35)
  end

  def test_text_field_removing_size
    expected = '<input id="post_title" maxlength="35" name="post[title]" type="text" value="Hello World" />'
    assert_dom_equal expected, text_field("post", "title", "maxlength" => 35, "size" => nil)
    assert_dom_equal expected, text_field("post", "title", maxlength: 35, size: nil)
  end

  def test_text_field_with_nil_value
    expected = '<input id="post_title" name="post[title]" type="text" />'
    assert_dom_equal expected, text_field("post", "title", value: nil)
  end

  def test_text_field_with_nil_name
    expected = '<input id="post_title" type="text" value="Hello World" />'
    assert_dom_equal expected, text_field("post", "title", name: nil)
  end

  def test_text_field_doesnt_change_param_values
    object_name = "post[]"
    expected = '<input id="post_123_title" name="post[123][title]" type="text" value="Hello World" />'
    assert_dom_equal expected, text_field(object_name, "title")
  end

  def test_file_field_has_no_size
    expected = '<input id="user_avatar" name="user[avatar]" type="file" />'
    assert_dom_equal expected, file_field("user", "avatar")
  end

  def test_file_field_with_multiple_behavior
    expected = '<input id="import_file" multiple="multiple" name="import[file][]" type="file" />'
    assert_dom_equal expected, file_field("import", "file", multiple: true)
  end

  def test_file_field_with_multiple_behavior_configured_include_hidden
    old_value = ActionView::Helpers::FormHelper.multiple_file_field_include_hidden
    ActionView::Helpers::FormHelper.multiple_file_field_include_hidden = true

    expected = '<input type="hidden" name="import[file][]" autocomplete="off" value="">' \
               '<input id="import_file" multiple="multiple" name="import[file][]" type="file" />'
    assert_dom_equal expected, file_field("import", "file", multiple: true)
  ensure
    ActionView::Helpers::FormHelper.multiple_file_field_include_hidden = old_value
  end

  def test_file_field_with_multiple_behavior_include_hidden_false
    expected = '<input id="import_file" multiple="multiple" name="import[file][]" type="file" />'
    assert_dom_equal expected, file_field("import", "file", multiple: true, include_hidden: false)
  end

  def test_file_field_with_multiple_behavior_and_explicit_name
    expected = '<input id="import_file" multiple="multiple" name="custom" type="file" />'
    assert_dom_equal expected, file_field("import", "file", multiple: true, name: "custom")
  end

  def test_file_field_with_multiple_behavior_and_explicit_name_configured_include_hidden
    old_value = ActionView::Helpers::FormHelper.multiple_file_field_include_hidden
    ActionView::Helpers::FormHelper.multiple_file_field_include_hidden = true

    expected = '<input type="hidden" name="custom" autocomplete="off" value="">' \
               '<input id="import_file" multiple="multiple" name="custom" type="file" />'
    assert_dom_equal expected, file_field("import", "file", multiple: true, name: "custom")
  ensure
    ActionView::Helpers::FormHelper.multiple_file_field_include_hidden = old_value
  end

  def test_file_field_with_multiple_include_hidden_includes_autocomplete
    ActionView::Base.with(remove_hidden_field_autocomplete: false) do
      expected = '<input type="hidden" name="import[file][]" value="" autocomplete="off">' \
                 '<input id="import_file" multiple="multiple" name="import[file][]" type="file" />'
      assert_dom_equal expected, file_field("import", "file", multiple: true, include_hidden: true)
    end
  end

  def test_file_field_with_multiple_include_hidden_omits_autocomplete
    ActionView::Base.with(remove_hidden_field_autocomplete: true) do
      expected = '<input type="hidden" name="import[file][]" value="">' \
                 '<input id="import_file" multiple="multiple" name="import[file][]" type="file" />'
      assert_dom_equal expected, file_field("import", "file", multiple: true, include_hidden: true)
    end
  end

  def test_file_field_with_multiple_include_hidden_carries_form_attribute
    ActionView::Base.with(remove_hidden_field_autocomplete: true) do
      expected = '<input type="hidden" name="import[file][]" value="" form="uploads">' \
                 '<input id="import_file" multiple="multiple" form="uploads" name="import[file][]" type="file" />'
      assert_dom_equal expected, file_field("import", "file", multiple: true, include_hidden: true, form: "uploads")
    end
  end

  def test_file_field_with_multiple_include_hidden_carries_disabled_attribute
    ActionView::Base.with(remove_hidden_field_autocomplete: true) do
      expected = '<input type="hidden" name="import[file][]" value="" disabled="disabled">' \
                 '<input id="import_file" disabled="disabled" multiple="multiple" name="import[file][]" type="file" />'
      assert_dom_equal expected, file_field("import", "file", multiple: true, include_hidden: true, disabled: true)
    end
  end

  def test_file_field_with_direct_upload_when_rails_direct_uploads_url_is_not_defined
    expected = '<input type="file" name="import[file]" id="import_file" />'
    assert_dom_equal expected, file_field("import", "file", direct_upload: true)
  end

  def test_file_field_with_direct_upload_when_rails_direct_uploads_url_is_defined
    @controller = WithActiveStorageRoutesControllers.new

    expected = '<input data-direct-upload-url="http://testtwo.host/rails/active_storage/direct_uploads" type="file" name="import[file]" id="import_file" />'
    assert_dom_equal expected, file_field("import", "file", direct_upload: true)
  end

  def test_file_field_with_direct_upload_dont_mutate_arguments
    original_options = { class: "pix", direct_upload: true }

    expected = '<input class="pix" type="file" name="import[file]" id="import_file" />'
    assert_dom_equal expected, file_field("import", "file", original_options)

    assert_equal({ class: "pix", direct_upload: true }, original_options)
  end

  def test_file_field_with_accept_attribute
    expected = '<input accept="image/*,video/*" type="file" name="import[file]" />'
    assert_dom_equal expected, file_field("import", "file", { accept: ["image/*", "video/*"], id: nil })
  end

  def test_file_field_with_direct_upload_includes_checksum_algorithm
    @controller = WithActiveStorageRoutesControllers.new

    expected = '<input data-direct-upload-url="http://testtwo.host/rails/active_storage/direct_uploads" data-checksum-algorithm="sha256" type="file" name="import[file]" id="import_file" />'
    assert_dom_equal expected, file_field("import", "file", direct_upload: true, data_checksum_algorithm: "sha256")
  end

  def test_file_field_with_direct_upload_defaults_checksum_algorithm_to_md5
    @controller = WithActiveStorageRoutesControllers.new

    expected = '<input data-direct-upload-url="http://testtwo.host/rails/active_storage/direct_uploads" type="file" name="import[file]" id="import_file" />'
    assert_dom_equal expected, file_field("import", "file", direct_upload: true)
  end

  def test_hidden_field
    assert_dom_equal(
      '<input id="post_title" name="post[title]" type="hidden" value="Hello World" autocomplete="off" />',
      hidden_field("post", "title")
    )
    assert_dom_equal(
      '<input id="post_secret" name="post[secret]" type="hidden" value="1" autocomplete="off" />',
      hidden_field("post", "secret?")
    )
  end

  def test_hidden_field_with_escapes
    @post.title = "<b>Hello World</b>"
    assert_dom_equal(
      '<input id="post_title" name="post[title]" type="hidden" value="&lt;b&gt;Hello World&lt;/b&gt;" autocomplete="off" />',
      hidden_field("post", "title")
    )
  end

  def test_hidden_field_with_nil_value
    expected = '<input id="post_title" name="post[title]" type="hidden" autocomplete="off" />'
    assert_dom_equal expected, hidden_field("post", "title", value: nil)
  end

  def test_hidden_field_with_options
    assert_dom_equal(
      '<input id="post_title" name="post[title]" type="hidden" value="Something Else" autocomplete="off" />',
      hidden_field("post", "title", value: "Something Else")
    )
  end

  def test_hidden_field_with_autocomplete
    assert_dom_equal(
      '<input id="session_username" name="session[username]" type="hidden" value="me@example.com" autocomplete="username" />',
      hidden_field("session", "username", value: "me@example.com", autocomplete: "username")
    )
  end

  def test_hidden_field_with_autocomplete_false
    assert_dom_equal(
      '<input id="post_title" name="post[title]" type="hidden" value="Something Else" />',
      hidden_field("post", "title", value: "Something Else", autocomplete: nil)
    )
  end

  def test_hidden_field_omits_autocomplete_when_remove_hidden_field_autocomplete_is_true
    ActionView::Base.with(remove_hidden_field_autocomplete: true) do
      assert_dom_equal(
        '<input id="post_title" name="post[title]" type="hidden" value="Hello World" />',
        hidden_field("post", "title")
      )
    end
  end

  def test_hidden_field_respects_explicit_autocomplete_when_remove_hidden_field_autocomplete_is_true
    ActionView::Base.with(remove_hidden_field_autocomplete: true) do
      assert_dom_equal(
        '<input id="session_username" name="session[username]" type="hidden" value="me@example.com" autocomplete="username" />',
        hidden_field("session", "username", value: "me@example.com", autocomplete: "username")
      )
    end
  end

  def test_text_field_with_custom_type
    assert_dom_equal(
      '<input id="user_email" name="user[email]" type="email" />',
      text_field("user", "email", type: "email")
    )
  end

  def test_checkbox_is_html_safe
    assert_predicate checkbox("post", "secret"), :html_safe?
  end

  def test_checkbox_checked_if_object_value_is_same_that_check_value
    assert_dom_equal(
      '<input name="post[secret]" type="hidden" value="0" autocomplete="off" /><input checked="checked" id="post_secret" name="post[secret]" type="checkbox" value="1" />',
      checkbox("post", "secret")
    )
  end

  def test_checkbox_not_checked_if_object_value_is_same_that_unchecked_value
    @post.secret = 0
    assert_dom_equal(
      '<input name="post[secret]" type="hidden" value="0" autocomplete="off" /><input id="post_secret" name="post[secret]" type="checkbox" value="1" />',
      checkbox("post", "secret")
    )
  end

  def test_checkbox_checked_if_option_checked_is_present
    assert_dom_equal(
      '<input name="post[secret]" type="hidden" value="0" autocomplete="off" /><input checked="checked" id="post_secret" name="post[secret]" type="checkbox" value="1" />',
      checkbox("post", "secret", "checked" => "checked")
    )
  end

  def test_checkbox_checked_if_object_value_is_true
    @post.secret = true
    assert_dom_equal(
      '<input name="post[secret]" type="hidden" value="0" autocomplete="off" /><input checked="checked" id="post_secret" name="post[secret]" type="checkbox" value="1" />',
      checkbox("post", "secret")
    )

    assert_dom_equal(
      '<input name="post[secret]" type="hidden" value="0" autocomplete="off" /><input checked="checked" id="post_secret" name="post[secret]" type="checkbox" value="1" />',
      checkbox("post", "secret?")
    )
  end

  def test_checkbox_checked_if_object_value_includes_checked_value
    @post.secret = ["0"]
    assert_dom_equal(
      '<input name="post[secret]" type="hidden" value="0" autocomplete="off" /><input id="post_secret" name="post[secret]" type="checkbox" value="1" />',
      checkbox("post", "secret")
    )

    @post.secret = ["1"]
    assert_dom_equal(
      '<input name="post[secret]" type="hidden" value="0" autocomplete="off" /><input checked="checked" id="post_secret" name="post[secret]" type="checkbox" value="1" />',
      checkbox("post", "secret")
    )

    @post.secret = Set.new(["1"])
    assert_dom_equal(
      '<input name="post[secret]" type="hidden" value="0" autocomplete="off" /><input checked="checked" id="post_secret" name="post[secret]" type="checkbox" value="1" />',
      checkbox("post", "secret")
    )
  end

  def test_checkbox_with_include_hidden_false
    @post.secret = false
    assert_dom_equal(
      '<input id="post_secret" name="post[secret]" type="checkbox" value="1" />',
      checkbox("post", "secret", include_hidden: false)
    )
  end

  def test_checkbox_with_explicit_checked_and_unchecked_values_when_object_value_is_string
    @post.secret = "on"
    assert_dom_equal(
      '<input name="post[secret]" type="hidden" value="off" autocomplete="off" /><input checked="checked" id="post_secret" name="post[secret]" type="checkbox" value="on" />',
      checkbox("post", "secret", {}, "on", "off")
    )

    @post.secret = "off"
    assert_dom_equal(
      '<input name="post[secret]" type="hidden" value="off" autocomplete="off" /><input id="post_secret" name="post[secret]" type="checkbox" value="on" />',
      checkbox("post", "secret", {}, "on", "off")
    )
  end

  def test_checkbox_with_explicit_checked_and_unchecked_values_when_object_value_is_boolean
    @post.secret = false
    assert_dom_equal(
      '<input name="post[secret]" type="hidden" value="true" autocomplete="off" /><input checked="checked" id="post_secret" name="post[secret]" type="checkbox" value="false" />',
      checkbox("post", "secret", {}, false, true)
    )

    @post.secret = true
    assert_dom_equal(
      '<input name="post[secret]" type="hidden" value="true" autocomplete="off" /><input id="post_secret" name="post[secret]" type="checkbox" value="false" />',
      checkbox("post", "secret", {}, false, true)
    )
  end

  def test_checkbox_with_explicit_checked_and_unchecked_values_when_object_value_is_integer
    @post.secret = 0
    assert_dom_equal(
      '<input name="post[secret]" type="hidden" value="1" autocomplete="off" /><input checked="checked" id="post_secret" name="post[secret]" type="checkbox" value="0" />',
      checkbox("post", "secret", {}, 0, 1)
    )

    @post.secret = 1
    assert_dom_equal(
      '<input name="post[secret]" type="hidden" value="1" autocomplete="off" /><input id="post_secret" name="post[secret]" type="checkbox" value="0" />',
      checkbox("post", "secret", {}, 0, 1)
    )

    @post.secret = 2
    assert_dom_equal(
      '<input name="post[secret]" type="hidden" value="1" autocomplete="off" /><input id="post_secret" name="post[secret]" type="checkbox" value="0" />',
      checkbox("post", "secret", {}, 0, 1)
    )
  end

  def test_checkbox_with_explicit_checked_and_unchecked_values_when_object_value_is_float
    @post.secret = 0.0
    assert_dom_equal(
      '<input name="post[secret]" type="hidden" value="1" autocomplete="off" /><input checked="checked" id="post_secret" name="post[secret]" type="checkbox" value="0" />',
      checkbox("post", "secret", {}, 0, 1)
    )

    @post.secret = 1.1
    assert_dom_equal(
      '<input name="post[secret]" type="hidden" value="1" autocomplete="off" /><input id="post_secret" name="post[secret]" type="checkbox" value="0" />',
      checkbox("post", "secret", {}, 0, 1)
    )

    @post.secret = 2.2
    assert_dom_equal(
      '<input name="post[secret]" type="hidden" value="1" autocomplete="off" /><input id="post_secret" name="post[secret]" type="checkbox" value="0" />',
      checkbox("post", "secret", {}, 0, 1)
    )
  end

  def test_checkbox_with_explicit_checked_and_unchecked_values_when_object_value_is_big_decimal
    @post.secret = BigDecimal(0)
    assert_dom_equal(
      '<input name="post[secret]" type="hidden" value="1" autocomplete="off" /><input checked="checked" id="post_secret" name="post[secret]" type="checkbox" value="0" />',
      checkbox("post", "secret", {}, 0, 1)
    )

    @post.secret = BigDecimal(1)
    assert_dom_equal(
      '<input name="post[secret]" type="hidden" value="1" autocomplete="off" /><input id="post_secret" name="post[secret]" type="checkbox" value="0" />',
      checkbox("post", "secret", {}, 0, 1)
    )

    @post.secret = BigDecimal(2.2, 1)
    assert_dom_equal(
      '<input name="post[secret]" type="hidden" value="1" autocomplete="off" /><input id="post_secret" name="post[secret]" type="checkbox" value="0" />',
      checkbox("post", "secret", {}, 0, 1)
    )
  end

  def test_checkbox_with_unchecked_value_hidden_autocomplete
    @post.secret = true
    assert_dom_equal(
      '<input name="post[secret]" type="hidden" value="true" autocomplete="off" /><input checked="checked" id="post_secret" name="post[secret]" type="checkbox" value="true" />',
      checkbox("post", "secret", {}, true, true)
    )
  end

  def test_checkbox_with_unchecked_value_omits_hidden_autocomplete
    ActionView::Base.with(remove_hidden_field_autocomplete: true) do
      @post.secret = true
      assert_dom_equal(
        '<input name="post[secret]" type="hidden" value="true" /><input checked="checked" id="post_secret" name="post[secret]" type="checkbox" value="true" />',
        checkbox("post", "secret", {}, true, true)
      )
    end
  end

  def test_checkbox_with_nil_unchecked_value
    @post.secret = "on"
    assert_dom_equal(
      '<input checked="checked" id="post_secret" name="post[secret]" type="checkbox" value="on" />',
      checkbox("post", "secret", {}, "on", nil)
    )
  end

  def test_checkbox_with_nil_unchecked_value_is_html_safe
    assert_predicate checkbox("post", "secret", {}, "on", nil), :html_safe?
  end

  def test_checkbox_with_multiple_behavior
    @post.comment_ids = [2, 3]
    assert_dom_equal(
      '<input name="post[comment_ids][]" type="hidden" value="0" autocomplete="off" /><input id="post_comment_ids_1" name="post[comment_ids][]" type="checkbox" value="1" />',
      checkbox("post", "comment_ids", { multiple: true }, 1)
    )
    assert_dom_equal(
      '<input name="post[comment_ids][]" type="hidden" value="0" autocomplete="off" /><input checked="checked" id="post_comment_ids_3" name="post[comment_ids][]" type="checkbox" value="3" />',
      checkbox("post", "comment_ids", { multiple: true }, 3)
    )
  end

  def test_checkbox_with_multiple_behavior_and_index
    @post.comment_ids = [2, 3]
    assert_dom_equal(
      '<input name="post[foo][comment_ids][]" type="hidden" value="0" autocomplete="off" /><input id="post_foo_comment_ids_1" name="post[foo][comment_ids][]" type="checkbox" value="1" />',
      checkbox("post", "comment_ids", { multiple: true, index: "foo" }, 1)
    )
    assert_dom_equal(
      '<input name="post[bar][comment_ids][]" type="hidden" value="0" autocomplete="off" /><input checked="checked" id="post_bar_comment_ids_3" name="post[bar][comment_ids][]" type="checkbox" value="3" />',
      checkbox("post", "comment_ids", { multiple: true, index: "bar" }, 3)
    )
  end

  def test_checkbox_disabled_disables_hidden_field
    assert_dom_equal(
      '<input name="post[secret]" type="hidden" value="0" disabled="disabled" autocomplete="off"/><input checked="checked" disabled="disabled" id="post_secret" name="post[secret]" type="checkbox" value="1" />',
      checkbox("post", "secret", disabled: true)
    )
  end

  def test_checkbox_form_html5_attribute
    assert_dom_equal(
      '<input form="new_form" name="post[secret]" type="hidden" value="0" autocomplete="off" /><input checked="checked" form="new_form" id="post_secret" name="post[secret]" type="checkbox" value="1" />',
      checkbox("post", "secret", form: "new_form")
    )
  end

  def test_radio_button
    assert_dom_equal('<input checked="checked" id="post_title_hello_world" name="post[title]" type="radio" value="Hello World" />',
      radio_button("post", "title", "Hello World")
    )
    assert_dom_equal('<input id="post_title_goodbye_world" name="post[title]" type="radio" value="Goodbye World" />',
      radio_button("post", "title", "Goodbye World")
    )
    assert_dom_equal('<input id="item_subobject_title_inside_world" name="item[subobject][title]" type="radio" value="inside world"/>',
      radio_button("item[subobject]", "title", "inside world")
    )
  end

  def test_radio_button_is_checked_with_integers
    assert_dom_equal('<input checked="checked" id="post_secret_1" name="post[secret]" type="radio" value="1" />',
      radio_button("post", "secret", "1")
    )
  end

  def test_radio_button_with_negative_integer_value
    assert_dom_equal('<input id="post_secret_-1" name="post[secret]" type="radio" value="-1" />',
      radio_button("post", "secret", "-1"))
  end

  def test_radio_button_respects_passed_in_id
    assert_dom_equal('<input checked="checked" id="foo" name="post[secret]" type="radio" value="1" />',
      radio_button("post", "secret", "1", id: "foo")
    )
  end

  def test_radio_button_with_booleans
    assert_dom_equal('<input id="post_secret_true" name="post[secret]" type="radio" value="true" />',
      radio_button("post", "secret", true)
    )

    assert_dom_equal('<input id="post_secret_false" name="post[secret]" type="radio" value="false" />',
      radio_button("post", "secret", false)
    )
  end

  def test_textarea_placeholder_without_locales
    I18n.with_locale :placeholder do
      assert_dom_equal(
        %{<textarea id="post_body" name="post[body]" placeholder="Body">\nBack to the hill and over it again!</textarea>},
        textarea(:post, :body, placeholder: true)
      )
    end
  end

  def test_textarea_placeholder_with_locales
    I18n.with_locale :placeholder do
      assert_dom_equal(
        %{<textarea id="post_title" name="post[title]" placeholder="What is this about?">\nHello World</textarea>},
        textarea(:post, :title, placeholder: true)
      )
    end
  end

  def test_textarea_placeholder_with_human_attribute_name
    I18n.with_locale :placeholder do
      assert_dom_equal(
        %{<textarea id="post_cost" name="post[cost]" placeholder="Total cost">\n</textarea>},
        textarea(:post, :cost, placeholder: true)
      )
    end
  end

  def test_textarea_placeholder_with_string_value
    I18n.with_locale :placeholder do
      assert_dom_equal(
        %{<textarea id="post_cost" name="post[cost]" placeholder="HOW MUCH?">\n</textarea>},
        textarea(:post, :cost, placeholder: "HOW MUCH?")
      )
    end
  end

  def test_textarea_placeholder_with_human_attribute_name_and_value
    I18n.with_locale :placeholder do
      assert_dom_equal(
        %{<textarea id="post_cost" name="post[cost]" placeholder="Pounds">\n</textarea>},
        textarea(:post, :cost, placeholder: :uk)
      )
    end
  end

  def test_textarea_placeholder_with_locales_and_value
    I18n.with_locale :placeholder do
      assert_dom_equal(
        %{<textarea id="post_written_on" name="post[written_on]" placeholder="Escrito en">\n2004-06-15</textarea>},
        textarea(:post, :written_on, placeholder: :spanish)
      )
    end
  end

  def test_textarea_placeholder_with_locales_and_nested_attributes
    I18n.with_locale :placeholder do
      form_for(@post, html: { id: "create-post" }) do |f|
        f.fields_for(:comments) do |cf|
          concat cf.textarea(:body, placeholder: true)
        end
      end

      expected = whole_form("/posts/123", "create-post", "edit_post", method: "patch") do
        %{<textarea id="post_comments_attributes_0_body" name="post[comments_attributes][0][body]" placeholder="Write body here">\n</textarea>}
      end

      assert_dom_equal expected, @rendered
    end
  end

  def test_textarea_placeholder_with_locales_fallback_and_nested_attributes
    I18n.with_locale :placeholder do
      form_for(@post, html: { id: "create-post" }) do |f|
        f.fields_for(:tags) do |cf|
          concat cf.textarea(:value, placeholder: true)
        end
      end

      expected = whole_form("/posts/123", "create-post", "edit_post", method: "patch") do
        %{<textarea id="post_tags_attributes_0_value" name="post[tags_attributes][0][value]" placeholder="Tag">\nnew tag</textarea>}
      end

      assert_dom_equal expected, @rendered
    end
  end

  def test_textarea
    assert_dom_equal(
      %{<textarea id="post_body" name="post[body]">\nBack to the hill and over it again!</textarea>},
      textarea("post", "body")
    )
  end

  def test_textarea_with_escapes
    @post.body = "Back to <i>the</i> hill and over it again!"
    assert_dom_equal(
      %{<textarea id="post_body" name="post[body]">\nBack to &lt;i&gt;the&lt;/i&gt; hill and over it again!</textarea>},
      textarea("post", "body")
    )
  end

  def test_textarea_with_alternate_value
    assert_dom_equal(
      %{<textarea id="post_body" name="post[body]">\nTesting alternate values.</textarea>},
      textarea("post", "body", value: "Testing alternate values.")
    )
  end

  def test_textarea_with_nil_alternate_value
    assert_dom_equal(
      %{<textarea id="post_body" name="post[body]">\n</textarea>},
      textarea("post", "body", value: nil)
    )
  end

  def test_inputs_use_before_type_cast_to_retain_information_from_validations_like_numericality
    assert_dom_equal(
      %{<textarea id="post_id" name="post[id]">\nomg</textarea>},
      textarea("post", "id")
    )
  end

  def test_inputs_dont_use_before_type_cast_when_value_did_not_come_from_user
    class << @post
      undef id_came_from_user?
      def id_came_from_user?; false; end
    end

    assert_dom_equal(
      %{<textarea id="post_id" name="post[id]">\n0</textarea>},
      textarea("post", "id")
    )
  end

  def test_inputs_use_before_typecast_when_object_doesnt_respond_to_came_from_user
    class << @post; undef id_came_from_user?; end
    assert_dom_equal(
      %{<textarea id="post_id" name="post[id]">\nomg</textarea>},
      textarea("post", "id")
    )
  end

  def test_textarea_with_html_entities
    @post.body = "The HTML Entity for & is &amp;"
    assert_dom_equal(
      %{<textarea id="post_body" name="post[body]">\nThe HTML Entity for &amp; is &amp;amp;</textarea>},
      textarea("post", "body")
    )
  end

  def test_textarea_with_size_option
    assert_dom_equal(
      %{<textarea cols="183" id="post_body" name="post[body]" rows="820">\nBack to the hill and over it again!</textarea>},
      textarea("post", "body", size: "183x820")
    )
  end

  def test_color_field_with_valid_hex_color_string
    expected = %{<input type="color" value="#000fff" name="car[color]" id="car_color" />}
    assert_dom_equal(expected, color_field("car", "color"))
  end

  def test_color_field_with_invalid_hex_color_string
    expected = %{<input type="color" value="#000000" name="car[color]" id="car_color" />}
    @car.color = "#1234TR"
    assert_dom_equal(expected, color_field("car", "color"))
  end

  def test_color_field_with_string_containing_hex_color_substring
    expected = %{<input type="color" value="#000000" name="car[color]" id="car_color"  />}
    @car.color = "Not a color #123456 at all"
    assert_dom_equal(expected, color_field("car", "color"))
  end

  def test_color_field_with_value_attr
    expected = %{<input type="color" value="#00FF00" name="car[color]" id="car_color" />}
    assert_dom_equal(expected, color_field("car", "color", value: "#00FF00"))
  end

  def test_color_field_with_explicit_nil_value
    expected = %{<input id="car_color" name="car[color]" type="color" />}
    assert_dom_equal(expected, color_field("car", "color", value: nil))
  end

  def test_search_field
    expected = %{<input id="contact_notes_query" name="contact[notes_query]" type="search" />}
    assert_dom_equal(expected, search_field("contact", "notes_query"))
  end

  def test_search_field_with_onsearch_value
    expected = %{<input onsearch="true" type="search" name="contact[notes_query]" id="contact_notes_query" incremental="true" />}
    assert_dom_equal(expected, search_field("contact", "notes_query", onsearch: true))
  end

  def test_search_field_with_autosave_true_uses_the_reversed_host
    expected = %{<input autosave="host.test" results="10" type="search" name="contact[notes_query]" id="contact_notes_query" />}
    assert_dom_equal(expected, search_field("contact", "notes_query", autosave: true))
  end

  def test_search_field_with_autosave_string_is_left_alone
    expected = %{<input autosave="com.example.www" results="10" type="search" name="contact[notes_query]" id="contact_notes_query" />}
    assert_dom_equal(expected, search_field("contact", "notes_query", autosave: "com.example.www"))
  end

  def test_search_field_with_autosave_does_not_override_given_results
    expected = %{<input autosave="host.test" results="3" type="search" name="contact[notes_query]" id="contact_notes_query" />}
    assert_dom_equal(expected, search_field("contact", "notes_query", autosave: true, results: 3))
  end

  def test_search_field_with_autosave_false_omits_results
    expected = %{<input autosave="false" type="search" name="contact[notes_query]" id="contact_notes_query" />}
    assert_dom_equal(expected, search_field("contact", "notes_query", autosave: false))
  end

  def test_telephone_field
    expected = %{<input id="user_cell" name="user[cell]" type="tel" />}
    assert_dom_equal(expected, telephone_field("user", "cell"))
  end

  def test_date_field
    expected = %{<input id="post_written_on" name="post[written_on]" type="date" value="2004-06-15" />}
    assert_dom_equal(expected, date_field("post", "written_on"))
  end

  def test_date_field_with_datetime_value
    expected = %{<input id="post_written_on" name="post[written_on]" type="date" value="2004-06-15" />}
    @post.written_on = DateTime.new(2004, 6, 15, 1, 2, 3)
    assert_dom_equal(expected, date_field("post", "written_on"))
  end

  def test_date_field_with_extra_attrs
    expected = %{<input id="post_written_on" step="2" max="2010-08-15" min="2000-06-15" name="post[written_on]" type="date" value="2004-06-15" />}
    @post.written_on = DateTime.new(2004, 6, 15)
    min_value = DateTime.new(2000, 6, 15)
    max_value = DateTime.new(2010, 8, 15)
    step = 2
    assert_dom_equal(expected, date_field("post", "written_on", min: min_value, max: max_value, step: step))
  end

  def test_date_field_with_value_attr
    expected = %{<input id="post_written_on" name="post[written_on]" type="date" value="2013-06-29" />}
    value = Date.new(2013, 6, 29)
    assert_dom_equal(expected, date_field("post", "written_on", value: value))
  end

  def test_date_field_with_nil_value_attr
    expected = %{<input id="post_written_on" name="post[written_on]" type="date"/>}
    assert_dom_equal(expected, date_field("post", "written_on", value: nil))
  end

  def test_date_field_with_datetime_value_attr
    expected = %{<input id="post_written_on" name="post[written_on]" type="date" value="2013-06-29" />}
    value = DateTime.new(2013, 6, 29)
    assert_dom_equal(expected, date_field("post", "written_on", value: value))
  end

  def test_date_field_with_timewithzone_value
    previous_time_zone, Time.zone = Time.zone, "UTC"
    expected = %{<input id="post_written_on" name="post[written_on]" type="date" value="2004-06-15" />}
    @post.written_on = Time.zone.parse("2004-06-15 15:30:45")
    assert_dom_equal(expected, date_field("post", "written_on"))
  ensure
    Time.zone = previous_time_zone
  end

  def test_date_field_with_nil_value
    expected = %{<input id="post_written_on" name="post[written_on]" type="date" />}
    @post.written_on = nil
    assert_dom_equal(expected, date_field("post", "written_on"))
  end

  def test_date_field_with_string_values_for_min_and_max
    expected = %{<input id="post_written_on" max="2010-08-15" min="2000-06-15" name="post[written_on]" type="date" value="2004-06-15" />}
    @post.written_on = DateTime.new(2004, 6, 15)
    min_value = "2000-06-15"
    max_value = "2010-08-15"
    assert_dom_equal(expected, date_field("post", "written_on", min: min_value, max: max_value))
  end

  def test_date_field_with_invalid_string_values_for_min_and_max
    expected = %{<input id="post_written_on" name="post[written_on]" type="date" value="2004-06-15" />}
    @post.written_on = DateTime.new(2004, 6, 15, 1, 2, 3)
    min_value = "foo"
    max_value = "bar"
    assert_dom_equal(expected, date_field("post", "written_on", min: min_value, max: max_value))
  end

  def test_time_field
    expected = %{<input id="post_written_on" name="post[written_on]" type="time" value="00:00:00.000" />}
    assert_dom_equal(expected, time_field("post", "written_on"))
  end

  def test_time_field_with_datetime_value
    expected = %{<input id="post_written_on" name="post[written_on]" type="time" value="01:02:03.000" />}
    @post.written_on = DateTime.new(2004, 6, 15, 1, 2, 3)
    assert_dom_equal(expected, time_field("post", "written_on"))
  end

  def test_time_field_with_extra_attrs
    expected = %{<input id="post_written_on" step="60" max="10:25:00.000" min="20:45:30.000" name="post[written_on]" type="time" value="01:02:03.000" />}
    @post.written_on = DateTime.new(2004, 6, 15, 1, 2, 3)
    min_value = DateTime.new(2000, 6, 15, 20, 45, 30)
    max_value = DateTime.new(2010, 8, 15, 10, 25, 00)
    step = 60
    assert_dom_equal(expected, time_field("post", "written_on", min: min_value, max: max_value, step: step))
  end

  def test_time_field_with_value_attr
    expected = %{<input id="post_written_on" name="post[written_on]" type="time" value="01:02:03.000" />}
    value = DateTime.new(2004, 6, 15, 1, 2, 3)
    assert_dom_equal(expected, time_field("post", "written_on", value: value))
  end

  def test_time_field_with_value_attr_that_excludes_seconds
    expected = %{<input id="post_written_on" name="post[written_on]" type="time" value="01:45" />}
    assert_dom_equal(expected, time_field("post", "written_on", value: "01:45"))
  end

  def test_time_field_with_timewithzone_value
    previous_time_zone, Time.zone = Time.zone, "UTC"
    expected = %{<input id="post_written_on" name="post[written_on]" type="time" value="01:02:03.000" />}
    @post.written_on = Time.zone.parse("2004-06-15 01:02:03")
    assert_dom_equal(expected, time_field("post", "written_on"))
  ensure
    Time.zone = previous_time_zone
  end

  def test_time_field_with_nil_value
    expected = %{<input id="post_written_on" name="post[written_on]" type="time" />}
    @post.written_on = nil
    assert_dom_equal(expected, time_field("post", "written_on"))
  end

  def test_time_field_with_string_values_for_min_and_max
    expected = %{<input id="post_written_on" max="10:25:00.000" min="20:45:30.000" name="post[written_on]" type="time" value="01:02:03.000" />}
    @post.written_on = DateTime.new(2004, 6, 15, 1, 2, 3)
    min_value = "20:45:30.000"
    max_value = "10:25:00.000"
    assert_dom_equal(expected, time_field("post", "written_on", min: min_value, max: max_value))
  end

  def test_time_field_with_invalid_string_values_for_min_and_max
    expected = %{<input id="post_written_on" name="post[written_on]" type="time" value="01:02:03.000" />}
    @post.written_on = DateTime.new(2004, 6, 15, 1, 2, 3)
    min_value = "foo"
    max_value = "bar"
    assert_dom_equal(expected, time_field("post", "written_on", min: min_value, max: max_value))
  end

  def test_time_field_without_seconds
    expected = %{<input id="post_written_on" name="post[written_on]" type="time" value="01:02" max="10:25" min="20:45" />}
    @post.written_on = DateTime.new(2004, 6, 15, 1, 2, 3)
    min_value = DateTime.new(2000, 6, 15, 20, 45, 30)
    max_value = DateTime.new(2010, 8, 15, 10, 25, 00)
    assert_dom_equal(expected, time_field("post", "written_on", include_seconds: false, min: min_value, max: max_value))
  end

  def test_datetime_field
    expected = %{<input id="post_written_on" name="post[written_on]" type="datetime-local" value="2004-06-15T00:00:00" />}
    assert_dom_equal(expected, datetime_field("post", "written_on"))
  end

  def test_datetime_field_with_datetime_value
    expected = %{<input id="post_written_on" name="post[written_on]" type="datetime-local" value="2004-06-15T01:02:03" />}
    @post.written_on = DateTime.new(2004, 6, 15, 1, 2, 3)
    assert_dom_equal(expected, datetime_field("post", "written_on"))
  end

  def test_datetime_field_with_extra_attrs
    expected = %{<input id="post_written_on" step="60" max="2010-08-15T10:25:00" min="2000-06-15T20:45:30" name="post[written_on]" type="datetime-local" value="2004-06-15T01:02:03" />}
    @post.written_on = DateTime.new(2004, 6, 15, 1, 2, 3)
    min_value = DateTime.new(2000, 6, 15, 20, 45, 30)
    max_value = DateTime.new(2010, 8, 15, 10, 25, 00)
    step = 60
    assert_dom_equal(expected, datetime_field("post", "written_on", min: min_value, max: max_value, step: step))
  end

  def test_datetime_field_with_value_attr
    expected = %{<input id="post_written_on" name="post[written_on]" type="datetime-local" value="2013-06-29T13:37:00" />}
    value = DateTime.new(2013, 6, 29, 13, 37)
    assert_dom_equal(expected, datetime_field("post", "written_on", value: value))
  end

  def test_datetime_field_with_timewithzone_value
    previous_time_zone, Time.zone = Time.zone, "UTC"
    expected = %{<input id="post_written_on" name="post[written_on]" type="datetime-local" value="2004-06-15T15:30:45" />}
    @post.written_on = Time.zone.parse("2004-06-15 15:30:45")
    assert_dom_equal(expected, datetime_field("post", "written_on"))
  ensure
    Time.zone = previous_time_zone
  end

  def test_datetime_field_with_nil_value
    expected = %{<input id="post_written_on" name="post[written_on]" type="datetime-local" />}
    @post.written_on = nil
    assert_dom_equal(expected, datetime_field("post", "written_on"))
  end

  def test_datetime_field_with_string_values_for_min_and_max
    expected = %{<input id="post_written_on" max="2010-08-15T10:25:00" min="2000-06-15T20:45:30" name="post[written_on]" type="datetime-local" value="2004-06-15T01:02:03" />}
    @post.written_on = DateTime.new(2004, 6, 15, 1, 2, 3)
    min_value = "2000-06-15T20:45:30"
    max_value = "2010-08-15T10:25:00"
    assert_dom_equal(expected, datetime_field("post", "written_on", min: min_value, max: max_value))
  end

  def test_datetime_field_with_invalid_string_values_for_min_and_max
    expected = %{<input id="post_written_on" name="post[written_on]" type="datetime-local" value="2004-06-15T01:02:03" />}
    @post.written_on = DateTime.new(2004, 6, 15, 1, 2, 3)
    min_value = "foo"
    max_value = "bar"
    assert_dom_equal(expected, datetime_field("post", "written_on", min: min_value, max: max_value))
  end

  def test_datetime_local_field
    expected = %{<input id="post_written_on" name="post[written_on]" type="datetime-local" value="2004-06-15T00:00:00" />}
    assert_dom_equal(expected, datetime_local_field("post", "written_on"))
  end

  def test_datetime_local_field_without_seconds
    expected = %{<input id="post_written_on" name="post[written_on]" type="datetime-local" value="2004-06-15T00:00" />}
    assert_dom_equal(expected, datetime_local_field("post", "written_on", include_seconds: false))
  end

  def test_datetime_local_field_with_value_attr_that_excludes_seconds
    expected = %{<input id="post_written_on" name="post[written_on]" type="datetime-local" value="2004-06-15T00:00" />}
    assert_dom_equal(expected, datetime_local_field("post", "written_on", value: "2004-06-15T00:00"))
  end

  def test_month_field
    expected = %{<input id="post_written_on" name="post[written_on]" type="month" value="2004-06" />}
    assert_dom_equal(expected, month_field("post", "written_on"))
  end

  def test_month_field_with_nil_value
    expected = %{<input id="post_written_on" name="post[written_on]" type="month" />}
    @post.written_on = nil
    assert_dom_equal(expected, month_field("post", "written_on"))
  end

  def test_month_field_with_datetime_value
    expected = %{<input id="post_written_on" name="post[written_on]" type="month" value="2004-06" />}
    @post.written_on = DateTime.new(2004, 6, 15, 1, 2, 3)
    assert_dom_equal(expected, month_field("post", "written_on"))
  end

  def test_month_field_with_extra_attrs
    expected = %{<input id="post_written_on" step="2" max="2010-12" min="2000-02" name="post[written_on]" type="month" value="2004-06" />}
    @post.written_on = DateTime.new(2004, 6, 15, 1, 2, 3)
    min_value = DateTime.new(2000, 2, 13)
    max_value = DateTime.new(2010, 12, 23)
    step = 2
    assert_dom_equal(expected, month_field("post", "written_on", min: min_value, max: max_value, step: step))
  end

  def test_month_field_with_datetime_value_attr
    expected = %{<input id="post_written_on" name="post[written_on]" type="month" value="2004-06" />}
    value = DateTime.new(2004, 6, 15, 1, 2, 3)
    assert_dom_equal(expected, month_field("post", "written_on", value: value))
  end

  def test_month_field_with_timewithzone_value
    previous_time_zone, Time.zone = Time.zone, "UTC"
    expected = %{<input id="post_written_on" name="post[written_on]" type="month" value="2004-06" />}
    @post.written_on = Time.zone.parse("2004-06-15 15:30:45")
    assert_dom_equal(expected, month_field("post", "written_on"))
  ensure
    Time.zone = previous_time_zone
  end

  def test_week_field
    expected = %{<input id="post_written_on" name="post[written_on]" type="week" value="2004-W25" />}
    assert_dom_equal(expected, week_field("post", "written_on"))
  end

  def test_week_field_with_nil_value
    expected = %{<input id="post_written_on" name="post[written_on]" type="week" />}
    @post.written_on = nil
    assert_dom_equal(expected, week_field("post", "written_on"))
  end

  def test_week_field_with_datetime_value
    expected = %{<input id="post_written_on" name="post[written_on]" type="week" value="2004-W25" />}
    @post.written_on = DateTime.new(2004, 6, 15, 1, 2, 3)
    assert_dom_equal(expected, week_field("post", "written_on"))
  end

  def test_week_field_with_extra_attrs
    expected = %{<input id="post_written_on" step="2" max="2010-W51" min="2000-W06" name="post[written_on]" type="week" value="2004-W25" />}
    @post.written_on = DateTime.new(2004, 6, 15, 1, 2, 3)
    min_value = DateTime.new(2000, 2, 13)
    max_value = DateTime.new(2010, 12, 23)
    step = 2
    assert_dom_equal(expected, week_field("post", "written_on", min: min_value, max: max_value, step: step))
  end

  def test_week_field_with_datetime_value_attr
    expected = %{<input id="post_written_on" name="post[written_on]" type="week" value="2004-W25" />}
    value = DateTime.new(2004, 6, 15, 1, 2, 3)
    assert_dom_equal(expected, week_field("post", "written_on", value: value))
  end

  def test_week_field_with_timewithzone_value
    previous_time_zone, Time.zone = Time.zone, "UTC"
    expected = %{<input id="post_written_on" name="post[written_on]" type="week" value="2004-W25" />}
    @post.written_on = Time.zone.parse("2004-06-15 15:30:45")
    assert_dom_equal(expected, week_field("post", "written_on"))
  ensure
    Time.zone = previous_time_zone
  end

  def test_week_field_week_number_base
    expected = %{<input id="post_written_on" name="post[written_on]" type="week" value="2015-W01" />}
    @post.written_on = DateTime.new(2015, 1, 1, 1, 2, 3)
    assert_dom_equal(expected, week_field("post", "written_on"))
  end

  def test_week_field_with_iso_week_year_boundary
    expected = %{<input id="post_written_on" name="post[written_on]" type="week" value="2015-W53" />}
    @post.written_on = DateTime.new(2016, 1, 1, 1, 2, 3)
    assert_dom_equal(expected, week_field("post", "written_on"))
  end

  def test_url_field
    expected = %{<input id="user_homepage" name="user[homepage]" type="url" />}
    assert_dom_equal(expected, url_field("user", "homepage"))
  end

  def test_email_field
    expected = %{<input id="user_address" name="user[address]" type="email" />}
    assert_dom_equal(expected, email_field("user", "address"))
  end

  def test_number_field
    expected = %{<input name="order[quantity]" max="9" id="order_quantity" type="number" min="1" />}
    assert_dom_equal(expected, number_field("order", "quantity", in: 1...10))
    expected = %{<input name="order[quantity]" size="30" max="9" id="order_quantity" type="number" min="1" />}
    assert_dom_equal(expected, number_field("order", "quantity", size: 30, in: 1...10))
  end

  def test_number_field_with_endless_range
    expected = %{<input name="order[quantity]" id="order_quantity" type="number" min="18" />}
    assert_dom_equal(expected, number_field("order", "quantity", in: 18..))
  end

  def test_number_field_with_beginless_range
    expected = %{<input name="order[quantity]" max="10" id="order_quantity" type="number" />}
    assert_dom_equal(expected, number_field("order", "quantity", in: ..10))
  end

  def test_range_input
    expected = %{<input name="hifi[volume]" step="0.1" max="11" id="hifi_volume" type="range" min="0" />}
    assert_dom_equal(expected, range_field("hifi", "volume", in: 0..11, step: 0.1))
    expected = %{<input name="hifi[volume]" step="0.1" size="30" max="11" id="hifi_volume" type="range" min="0" />}
    assert_dom_equal(expected, range_field("hifi", "volume", size: 30, in: 0..11, step: 0.1))
  end

  def test_explicit_name
    assert_dom_equal(
      '<input id="post_title" name="dont guess" type="text" value="Hello World" />',
      text_field("post", "title", "name" => "dont guess")
    )
    assert_dom_equal(
      %{<textarea id="post_body" name="really!">\nBack to the hill and over it again!</textarea>},
      textarea("post", "body", "name" => "really!")
    )
    assert_dom_equal(
      '<input name="i mean it" type="hidden" value="0" autocomplete="off" /><input checked="checked" id="post_secret" name="i mean it" type="checkbox" value="1" />',
      checkbox("post", "secret", "name" => "i mean it")
    )
    assert_dom_equal(
      text_field("post", "title", "name" => "dont guess"),
      text_field("post", "title", name: "dont guess")
    )
    assert_dom_equal(
      textarea("post", "body", "name" => "really!"),
      textarea("post", "body", name: "really!")
    )
    assert_dom_equal(
      checkbox("post", "secret", "name" => "i mean it"),
      checkbox("post", "secret", name: "i mean it")
    )
  end

  def test_explicit_id
    assert_dom_equal(
      '<input id="dont guess" name="post[title]" type="text" value="Hello World" />',
      text_field("post", "title", "id" => "dont guess")
    )
    assert_dom_equal(
      %{<textarea id="really!" name="post[body]">\nBack to the hill and over it again!</textarea>},
      textarea("post", "body", "id" => "really!")
    )
    assert_dom_equal(
      '<input name="post[secret]" type="hidden" value="0" autocomplete="off" /><input checked="checked" id="i mean it" name="post[secret]" type="checkbox" value="1" />',
      checkbox("post", "secret", "id" => "i mean it")
    )
    assert_dom_equal(
      text_field("post", "title", "id" => "dont guess"),
      text_field("post", "title", id: "dont guess")
    )
    assert_dom_equal(
      textarea("post", "body", "id" => "really!"),
      textarea("post", "body", id: "really!")
    )
    assert_dom_equal(
      checkbox("post", "secret", "id" => "i mean it"),
      checkbox("post", "secret", id: "i mean it")
    )
  end

  def test_nil_id
    assert_dom_equal(
      '<input name="post[title]" type="text" value="Hello World" />',
      text_field("post", "title", "id" => nil)
    )
    assert_dom_equal(
      %{<textarea name="post[body]">\nBack to the hill and over it again!</textarea>},
      textarea("post", "body", "id" => nil)
    )
    assert_dom_equal(
      '<input name="post[secret]" type="hidden" value="0" autocomplete="off" /><input checked="checked" name="post[secret]" type="checkbox" value="1" />',
      checkbox("post", "secret", "id" => nil)
    )
    assert_dom_equal(
      '<input type="radio" name="post[secret]" value="0" />',
      radio_button("post", "secret", "0", "id" => nil)
    )
    assert_dom_equal(
      '<select name="post[secret]"></select>',
      select("post", "secret", [], {}, { "id" => nil })
    )
    assert_dom_equal(
      text_field("post", "title", "id" => nil),
      text_field("post", "title", id: nil)
    )
    assert_dom_equal(
      textarea("post", "body", "id" => nil),
      textarea("post", "body", id: nil)
    )
    assert_dom_equal(
      checkbox("post", "secret", "id" => nil),
      checkbox("post", "secret", id: nil)
    )
    assert_dom_equal(
      radio_button("post", "secret", "0", "id" => nil),
      radio_button("post", "secret", "0", id: nil)
    )
  end

  def test_index
    assert_dom_equal(
      '<input name="post[5][title]" id="post_5_title" type="text" value="Hello World" />',
      text_field("post", "title", "index" => 5)
    )
    assert_dom_equal(
      %{<textarea name="post[5][body]" id="post_5_body">\nBack to the hill and over it again!</textarea>},
      textarea("post", "body", "index" => 5)
    )
    assert_dom_equal(
      '<input name="post[5][secret]" type="hidden" value="0" autocomplete="off" /><input checked="checked" name="post[5][secret]" type="checkbox" value="1" id="post_5_secret" />',
      checkbox("post", "secret", "index" => 5)
    )
    assert_dom_equal(
      text_field("post", "title", "index" => 5),
      text_field("post", "title", "index" => 5)
    )
    assert_dom_equal(
      textarea("post", "body", "index" => 5),
      textarea("post", "body", "index" => 5)
    )
    assert_dom_equal(
      checkbox("post", "secret", "index" => 5),
      checkbox("post", "secret", "index" => 5)
    )
  end

  def test_index_with_nil_id
    assert_dom_equal(
      '<input name="post[5][title]" type="text" value="Hello World" />',
      text_field("post", "title", "index" => 5, "id" => nil)
    )
    assert_dom_equal(
      %{<textarea name="post[5][body]">\nBack to the hill and over it again!</textarea>},
      textarea("post", "body", "index" => 5, "id" => nil)
    )
    assert_dom_equal(
      '<input name="post[5][secret]" type="hidden" value="0" autocomplete="off" /><input checked="checked" name="post[5][secret]" type="checkbox" value="1" />',
      checkbox("post", "secret", "index" => 5, "id" => nil)
    )
    assert_dom_equal(
      text_field("post", "title", "index" => 5, "id" => nil),
      text_field("post", "title", index: 5, id: nil)
    )
    assert_dom_equal(
      textarea("post", "body", "index" => 5, "id" => nil),
      textarea("post", "body", index: 5, id: nil)
    )
    assert_dom_equal(
      checkbox("post", "secret", "index" => 5, "id" => nil),
      checkbox("post", "secret", index: 5, id: nil)
    )
  end

  def test_auto_index
    pid = 123
    assert_dom_equal(
      %{<label for="post_#{pid}_title">Title</label>},
      label("post[]", "title")
    )
    assert_dom_equal(
      %{<input id="post_#{pid}_title" name="post[#{pid}][title]" type="text" value="Hello World" />},
      text_field("post[]", "title")
    )
    assert_dom_equal(
      %{<textarea id="post_#{pid}_body" name="post[#{pid}][body]">\nBack to the hill and over it again!</textarea>},
      textarea("post[]", "body")
    )
    assert_dom_equal(
      %{<input name="post[#{pid}][secret]" type="hidden" value="0" autocomplete="off" /><input checked="checked" id="post_#{pid}_secret" name="post[#{pid}][secret]" type="checkbox" value="1" />},
      checkbox("post[]", "secret")
    )
    assert_dom_equal(
      %{<input checked="checked" id="post_#{pid}_title_hello_world" name="post[#{pid}][title]" type="radio" value="Hello World" />},
      radio_button("post[]", "title", "Hello World")
    )
    assert_dom_equal(
      %{<input id="post_#{pid}_title_goodbye_world" name="post[#{pid}][title]" type="radio" value="Goodbye World" />},
      radio_button("post[]", "title", "Goodbye World")
    )
  end

  def test_auto_index_with_nil_id
    pid = 123
    assert_dom_equal(
      %{<input name="post[#{pid}][title]" type="text" value="Hello World" />},
      text_field("post[]", "title", id: nil)
    )
    assert_dom_equal(
      %{<textarea name="post[#{pid}][body]">\nBack to the hill and over it again!</textarea>},
      textarea("post[]", "body", id: nil)
    )
    assert_dom_equal(
      %{<input name="post[#{pid}][secret]" type="hidden" value="0" autocomplete="off" /><input checked="checked" name="post[#{pid}][secret]" type="checkbox" value="1" />},
      checkbox("post[]", "secret", id: nil)
    )
    assert_dom_equal(
      %{<input checked="checked" name="post[#{pid}][title]" type="radio" value="Hello World" />},
       radio_button("post[]", "title", "Hello World", id: nil)
    )
    assert_dom_equal(
      %{<input name="post[#{pid}][title]" type="radio" value="Goodbye World" />},
      radio_button("post[]", "title", "Goodbye World", id: nil)
    )
  end

  def test_form_for_requires_block
    error = assert_raises(ArgumentError) do
      form_for(@post, html: { id: "create-post" })
    end
    assert_equal "Missing block", error.message
  end

  def test_form_for_requires_arguments
    error = assert_raises(ArgumentError) do
      form_for(nil, html: { id: "create-post" }) do
      end
    end
    assert_equal "First argument in form cannot contain nil or be empty", error.message

    error = assert_raises(ArgumentError) do
      form_for([nil, nil], html: { id: "create-post" }) do
      end
    end
    assert_equal "First argument in form cannot contain nil or be empty", error.message
  end

  def test_form_for
    form_for(@post, html: { id: "create-post" }) do |f|
      concat f.label(:title) { "The Title" }
      concat f.text_field(:title)
      concat f.textarea(:body)
      concat f.checkbox(:secret)
      concat f.submit("Create post")
      concat f.button("Create post")
      concat f.button {
        concat content_tag(:span, "Create post")
      }
    end

    expected = whole_form("/posts/123", "create-post", "edit_post", method: "patch") do
      "<label for='post_title'>The Title</label>" \
      "<input name='post[title]' type='text' id='post_title' value='Hello World' />" \
      "<textarea name='post[body]' id='post_body'>\nBack to the hill and over it again!</textarea>" \
      "<input name='post[secret]' type='hidden' value='0' autocomplete='off' />" \
      "<input name='post[secret]' checked='checked' type='checkbox' id='post_secret' value='1' />" \
      "<input name='commit' data-disable-with='Create post' type='submit' value='Create post' />" \
      "<button name='button' type='submit'>Create post</button>" \
      "<button name='button' type='submit'><span>Create post</span></button>"
    end

    assert_dom_equal expected, @rendered
  end


  def test_form_for_text_area_alias
    form_for(@post, html: { id: "create-post" }) do |f|
      concat f.text_area(:body)
    end

    expected = whole_form("/posts/123", "create-post", "edit_post", method: "patch") do
      "<textarea name='post[body]' id='post_body'>\nBack to the hill and over it again!</textarea>" \
    end

    assert_dom_equal expected, @rendered
  end

  def test_form_for_is_not_affected_by_form_with_generates_ids
    old_value = ActionView::Helpers::FormHelper.form_with_generates_ids
    ActionView::Helpers::FormHelper.form_with_generates_ids = false

    form_for(@post, html: { id: "create-post" }) do |f|
      concat f.label(:title) { "The Title" }
      concat f.text_field(:title)
      concat f.textarea(:body)
      concat f.checkbox(:secret)
      concat f.submit("Create post")
      concat f.button("Create post")
      concat f.button {
        concat content_tag(:span, "Create post")
      }
    end

    expected = whole_form("/posts/123", "create-post", "edit_post", method: "patch") do
      "<label for='post_title'>The Title</label>" \
      "<input name='post[title]' type='text' id='post_title' value='Hello World' />" \
      "<textarea name='post[body]' id='post_body'>\nBack to the hill and over it again!</textarea>" \
      "<input name='post[secret]' type='hidden' value='0' autocomplete='off' />" \
      "<input name='post[secret]' checked='checked' type='checkbox' id='post_secret' value='1' />" \
      "<input name='commit' data-disable-with='Create post' type='submit' value='Create post' />" \
      "<button name='button' type='submit'>Create post</button>" \
      "<button name='button' type='submit'><span>Create post</span></button>"
    end

    assert_dom_equal expected, @rendered
  ensure
    ActionView::Helpers::FormHelper.form_with_generates_ids = old_value
  end

  def test_form_for_id
    form_for(Post.new) do |form|
      concat form.button(form: form.id)
    end

    expected = whole_form("/posts", "new_post", "new_post") do
      '<button name="button" type="submit" form="new_post">Create Post</button>'
    end

    assert_dom_equal expected, @rendered
  end

  def test_form_for_false_url
    form_for(Post.new, url: false) do |form|
    end

    expected = whole_form(false, "new_post", "new_post")

    assert_dom_equal expected, @rendered
  end

  def test_form_for_false_action
    form_for(Post.new, html: { action: false }) do |form|
    end

    expected = whole_form(false, "new_post", "new_post")

    assert_dom_equal expected, @rendered
  end

  def test_field_id_with_model
    value = field_id(Post.new, :title)

    assert_equal "post_title", value
  end

  def test_field_id_with_predicate_method
    value = field_id(Post.new, :secret?)

    assert_equal "post_secret", value
  end

  def test_label_text
    assert_equal("Title", label_text("post", "title"))
    assert_equal("Secret?", label_text("post", "secret?"))
    assert_equal("Title", label_text(:post, :title))
    assert_equal("Secret?", label_text(:post, :secret?))
  end

  def test_label_text_with_value
    I18n.with_locale :label do
      assert_equal("Published", label_text(:post, :published, value: true))
      assert_equal("Draft", label_text(:post, :published, value: false))
    end
  end

  def test_label_text_with_nil_object_name
    assert_equal "Title", label_text(nil, :title)
    assert_equal "Delegate Title", label_text(nil, :title, object: PostDelegator.new)
  end

  def test_label_text_with_locales_strings
    I18n.with_locale :label do
      assert_equal("Write entire text here", label_text("post", "body"))
    end
  end

  def test_label_text_with_human_attribute_name
    I18n.with_locale :label do
      assert_equal("Total cost", label_text(:post, :cost))
    end
  end

  def test_label_text_with_locales_symbols
    I18n.with_locale :label do
      assert_equal("Write entire text here", label_text(:post, :body))
    end
  end

  def test_label_text_with_locales_and_nested_attributes
    I18n.with_locale :label do
      fields_for(@post) do |f|
        f.fields_for(:comments) do |cf|
          assert_equal "Write body here", cf.label_text(:body)
        end
      end
    end
  end

  def test_label_text_with_non_active_record_object
    fields_for(Customer.new) do |f|
      assert_equal "Name", f.label_text(:name)
    end
  end

  def test_label_text_is_not_html_safe
    I18n.with_locale :label do
      text = label_text(:post, :body_html)

      assert_equal %{Write entire text <a href="/">here</a>}, text
      assert_not_predicate text, :html_safe?
    end
  end

  def test_label_text_with_to_model
    assert_equal(
      "Delegate Title",
      label_text(:post_delegator, :title)
    )
  end

  def test_label_text_with_to_model_and_overridden_model_name
    I18n.with_locale :label do
      assert_equal(
        "Delegate model_name title",
        label_text(:post_delegator, :title)
      )
    end
  end

  def test_form_for_field_id
    form_for(Post.new) do |form|
      concat form.label(:title)
      concat form.text_field(:title, aria: { describedby: form.field_id(:title, :error) })
      concat tag.span("is blank", id: form.field_id(:title, :error))
    end

    expected = whole_form("/posts", "new_post", "new_post") do
      '<label for="post_title">Title</label>' \
      '<input id="post_title" name="post[title]" type="text" aria-describedby="post_title_error">' \
      '<span id="post_title_error">is blank</span>'
    end

    assert_dom_equal expected, @rendered
  end

  def test_form_for_field_id_with_index
    form_for(Post.new, index: 1) do |form|
      concat form.text_field(:title, aria: { describedby: form.field_id(:title, :error) })
      concat tag.span("is blank", id: form.field_id(:title, :error))
    end

    expected = whole_form("/posts", "new_post", "new_post") do
      '<input id="post_1_title" name="post[1][title]" type="text" aria-describedby="post_1_title_error">' \
      '<span id="post_1_title_error">is blank</span>'
    end

    assert_dom_equal expected, @rendered
  end

  def test_form_for_field_name_with_blank_as
    form_for(Post.new, as: "") do |form|
      concat form.text_field(:title, name: form.field_name(:title))
    end

    expected = whole_form("/posts", "new_", "new_") do
      %(<input id="title" name="title" type="text">)
    end

    assert_dom_equal expected, @rendered
  end

  def test_form_for_field_id_with_namespace
    form_for(Post.new, namespace: :special) do |form|
      concat form.label(:title)
      concat form.text_field(:title, aria: { describedby: form.field_id(:title, :error) })
      concat tag.span("is blank", id: form.field_id(:title, :error))
    end

    expected = whole_form("/posts", "special_new_post", "new_post") do
      '<label for="special_post_title">Title</label>' \
      '<input id="special_post_title" name="post[title]" type="text" aria-describedby="special_post_title_error">' \
      '<span id="special_post_title_error">is blank</span>'
    end

    assert_dom_equal expected, @rendered
  end

  def test_form_for_field_name_with_blank_as_and_multiple
    form_for(Post.new, as: "") do |form|
      concat form.text_field(:title, name: form.field_name(:title, multiple: true))
    end

    expected = whole_form("/posts", "new_", "new_") do
      %(<input id="title" name="title[]" type="text">)
    end

    assert_dom_equal expected, @rendered
  end

  def test_form_for_field_name_without_method_names_or_multiple_or_index
    form_for(Post.new) do |form|
      concat form.text_field(:title, name: form.field_name(:title))
    end

    expected = whole_form("/posts", "new_post", "new_post") do
      %(<input id="post_title" name="post[title]" type="text">)
    end

    assert_dom_equal expected, @rendered
  end

  def test_form_for_field_name_without_method_names_and_multiple
    form_for(Post.new) do |form|
      concat form.text_field(:title, name: form.field_name(:title, multiple: true))
    end

    expected = whole_form("/posts", "new_post", "new_post") do
      %(<input id="post_title" name="post[title][]" type="text">)
    end

    assert_dom_equal expected, @rendered
  end

  def test_form_for_field_name_without_method_names_and_index
    form_for(Post.new, index: 1) do |form|
      concat form.text_field(:title, name: form.field_name(:title))
    end

    expected = whole_form("/posts", "new_post", "new_post") do
      %(<input id="post_1_title" name="post[1][title]" type="text">)
    end

    assert_dom_equal expected, @rendered
  end

  def test_form_for_field_name_without_method_names_and_index_and_multiple
    form_for(Post.new, index: 1) do |form|
      concat form.text_field(:title, name: form.field_name(:title, multiple: true))
    end

    expected = whole_form("/posts", "new_post", "new_post") do
      %(<input id="post_1_title" name="post[1][title][]" type="text">)
    end

    assert_dom_equal expected, @rendered
  end

  def test_form_for_field_name_with_method_names
    form_for(Post.new) do |form|
      concat form.text_field(:title, name: form.field_name(:title, :subtitle))
    end

    expected = whole_form("/posts", "new_post", "new_post") do
      %(<input id="post_title" name="post[title][subtitle]" type="text">)
    end

    assert_dom_equal expected, @rendered
  end

  def test_form_for_field_name_with_method_names_and_index
    form_for(Post.new, index: 1) do |form|
      concat form.text_field(:title, name: form.field_name(:title, :subtitle))
    end

    expected = whole_form("/posts", "new_post", "new_post") do
      %(<input id="post_1_title" name="post[1][title][subtitle]" type="text">)
    end

    assert_dom_equal expected, @rendered
  end

  def test_form_for_field_name_with_method_names_and_multiple
    form_for(Post.new) do |form|
      concat form.text_field(:title, name: form.field_name(:title, :subtitle, multiple: true))
    end

    expected = whole_form("/posts", "new_post", "new_post") do
      %(<input id="post_title" name="post[title][subtitle][]" type="text">)
    end

    assert_dom_equal expected, @rendered
  end

  def test_form_for_field_name_with_method_names_and_multiple_and_index
    form_for(Post.new, index: 1) do |form|
      concat form.text_field(:title, name: form.field_name(:title, :subtitle, multiple: true))
    end

    expected = whole_form("/posts", "new_post", "new_post") do
      %(<input id="post_1_title" name="post[1][title][subtitle][]" type="text">)
    end

    assert_dom_equal expected, @rendered
  end

  def test_form_for_field_id_with_namespace_and_index
    form_for(Post.new, namespace: :special, index: 1) do |form|
      concat form.text_field(:title, aria: { describedby: form.field_id(:title, :error) })
      concat tag.span("is blank", id: form.field_id(:title, :error))
    end

    expected = whole_form("/posts", "special_new_post", "new_post") do
      '<input id="special_post_1_title" name="post[1][title]" type="text" aria-describedby="special_post_1_title_error">' \
      '<span id="special_post_1_title_error">is blank</span>'
    end

    assert_dom_equal expected, @rendered
  end

  def test_form_for_with_nested_attributes_field_id
    post, comment, tag = Post.new, Comment.new, Tag.new
    comment.relevances = [tag]
    post.comments = [comment]
    form_for(post) do |form|
      form.fields_for(:comments) do |comment_form|
        concat comment_form.field_id :relevances_attributes
      end
    end

    expected = whole_form("/posts", "new_post", "new_post") do
      "post_comments_attributes_0_relevances_attributes"
    end

    assert_dom_equal expected, @rendered
  end

  def test_form_for_with_nested_attributes_field_name
    post, comment, tag = Post.new, Comment.new, Tag.new
    comment.relevances = [tag]
    post.comments = [comment]
    form_for(post) do |form|
      form.fields_for(:comments) do |comment_form|
        concat comment_form.field_name :relevances_attributes
      end
    end

    expected = whole_form("/posts", "new_post", "new_post") do
      "post[comments_attributes][0][relevances_attributes]"
    end

    assert_dom_equal expected, @rendered
  end

  def test_form_for_with_nested_attributes_field_name_multiple
    post, comment, tag = Post.new, Comment.new, Tag.new
    comment.relevances = [tag]
    post.comments = [comment]
    form_for(post) do |form|
      form.fields_for(:comments) do |comment_form|
        concat comment_form.field_name :relevances_attributes, multiple: true
      end
    end

    expected = whole_form("/posts", "new_post", "new_post") do
      "post[comments_attributes][0][relevances_attributes][]"
    end

    assert_dom_equal expected, @rendered
  end

  def test_form_for_with_collection_radio_buttons
    post = Post.new
    def post.active; false; end
    form_for(post) do |f|
      concat f.collection_radio_buttons(:active, [true, false], :to_s, :to_s)
    end

    expected = whole_form("/posts", "new_post", "new_post") do
      "<input type='hidden' name='post[active]' value='' autocomplete='off' />" \
      "<input id='post_active_true' name='post[active]' type='radio' value='true' />" \
      "<label for='post_active_true'>true</label>" \
      "<input checked='checked' id='post_active_false' name='post[active]' type='radio' value='false' />" \
      "<label for='post_active_false'>false</label>"
    end

    assert_dom_equal expected, @rendered
  end

  def test_form_for_with_collection_radio_buttons_with_custom_builder_block
    post = Post.new
    def post.active; false; end

    form_for(post) do |f|
      rendered_radio_buttons = f.collection_radio_buttons(:active, [true, false], :to_s, :to_s) do |b|
        b.label { b.radio_button + b.text }
      end
      concat rendered_radio_buttons
    end

    expected = whole_form("/posts", "new_post", "new_post") do
      "<input type='hidden' name='post[active]' value='' autocomplete='off' />" \
      "<label for='post_active_true'>" \
      "<input id='post_active_true' name='post[active]' type='radio' value='true' />" \
      "true</label>" \
      "<label for='post_active_false'>" \
      "<input checked='checked' id='post_active_false' name='post[active]' type='radio' value='false' />" \
      "false</label>"
    end

    assert_dom_equal expected, @rendered
  end

  def test_form_for_with_collection_radio_buttons_with_custom_builder_block_does_not_leak_the_template
    post = Post.new
    def post.active; false; end
    def post.id; 1; end

    form_for(post) do |f|
      rendered_radio_buttons = f.collection_radio_buttons(:active, [true, false], :to_s, :to_s) do |b|
        b.label { b.radio_button + b.text }
      end
      concat rendered_radio_buttons
      concat f.hidden_field :id
    end

    expected = whole_form("/posts", "new_post_1", "new_post") do
      "<input type='hidden' name='post[active]' value='' autocomplete='off' />" \
      "<label for='post_active_true'>" \
      "<input id='post_active_true' name='post[active]' type='radio' value='true' />" \
      "true</label>" \
      "<label for='post_active_false'>" \
      "<input checked='checked' id='post_active_false' name='post[active]' type='radio' value='false' />" \
      "false</label>" \
      "<input id='post_id' name='post[id]' type='hidden' value='1' autocomplete='off' />"
    end

    assert_dom_equal expected, @rendered
  end

  def test_form_with_namespace_and_with_collection_radio_buttons
    post = Post.new
    def post.active; false; end

    form_for(post, namespace: "foo") do |f|
      concat f.collection_radio_buttons(:active, [true, false], :to_s, :to_s)
    end

    expected = whole_form("/posts", "foo_new_post", "new_post") do
      "<input type='hidden' name='post[active]' value='' autocomplete='off' />" \
      "<input id='foo_post_active_true' name='post[active]' type='radio' value='true' />" \
      "<label for='foo_post_active_true'>true</label>" \
      "<input checked='checked' id='foo_post_active_false' name='post[active]' type='radio' value='false' />" \
      "<label for='foo_post_active_false'>false</label>"
    end

    assert_dom_equal expected, @rendered
  end

  def test_form_with_index_and_with_collection_radio_buttons
    post = Post.new
    def post.active; false; end

    form_for(post, index: "1") do |f|
      concat f.collection_radio_buttons(:active, [true, false], :to_s, :to_s)
    end

    expected = whole_form("/posts", "new_post", "new_post") do
      "<input type='hidden' name='post[1][active]' value='' autocomplete='off' />" \
      "<input id='post_1_active_true' name='post[1][active]' type='radio' value='true' />" \
      "<label for='post_1_active_true'>true</label>" \
      "<input checked='checked' id='post_1_active_false' name='post[1][active]' type='radio' value='false' />" \
      "<label for='post_1_active_false'>false</label>"
    end

    assert_dom_equal expected, @rendered
  end

  def test_form_for_with_collection_checkboxes
    post = Post.new
    def post.tag_ids; [1, 3]; end
    collection = (1..3).map { |i| [i, "Tag #{i}"] }
    form_for(post) do |f|
      concat f.collection_checkboxes(:tag_ids, collection, :first, :last)
    end

    expected = whole_form("/posts", "new_post", "new_post") do
      "<input name='post[tag_ids][]' type='hidden' value='' autocomplete='off' />" \
      "<input checked='checked' id='post_tag_ids_1' name='post[tag_ids][]' type='checkbox' value='1' />" \
      "<label for='post_tag_ids_1'>Tag 1</label>" \
      "<input id='post_tag_ids_2' name='post[tag_ids][]' type='checkbox' value='2' />" \
      "<label for='post_tag_ids_2'>Tag 2</label>" \
      "<input checked='checked' id='post_tag_ids_3' name='post[tag_ids][]' type='checkbox' value='3' />" \
      "<label for='post_tag_ids_3'>Tag 3</label>"
    end

    assert_dom_equal expected, @rendered
  end

  def test_form_for_with_collection_checkboxes_with_custom_builder_block
    post = Post.new
    def post.tag_ids; [1, 3]; end
    collection = (1..3).map { |i| [i, "Tag #{i}"] }
    form_for(post) do |f|
      rendered_checkboxes = f.collection_checkboxes(:tag_ids, collection, :first, :last) do |b|
        b.label { b.checkbox + b.text }
      end
      concat rendered_checkboxes
    end

    expected = whole_form("/posts", "new_post", "new_post") do
      "<input name='post[tag_ids][]' type='hidden' value='' autocomplete='off' />" \
      "<label for='post_tag_ids_1'>" \
      "<input checked='checked' id='post_tag_ids_1' name='post[tag_ids][]' type='checkbox' value='1' />" \
      "Tag 1</label>" \
      "<label for='post_tag_ids_2'>" \
      "<input id='post_tag_ids_2' name='post[tag_ids][]' type='checkbox' value='2' />" \
      "Tag 2</label>" \
      "<label for='post_tag_ids_3'>" \
      "<input checked='checked' id='post_tag_ids_3' name='post[tag_ids][]' type='checkbox' value='3' />" \
      "Tag 3</label>"
    end

    assert_dom_equal expected, @rendered
  end

  def test_form_for_with_collection_checkboxes_with_custom_builder_block_does_not_leak_the_template
    post = Post.new
    def post.tag_ids; [1, 3]; end
    def post.id; 1; end
    collection = (1..3).map { |i| [i, "Tag #{i}"] }

    form_for(post) do |f|
      rendered_checkboxes = f.collection_checkboxes(:tag_ids, collection, :first, :last) do |b|
        b.label { b.checkbox + b.text }
      end
      concat rendered_checkboxes
      concat f.hidden_field :id
    end

    expected = whole_form("/posts", "new_post_1", "new_post") do
      "<input name='post[tag_ids][]' type='hidden' value='' autocomplete='off' />" \
      "<label for='post_tag_ids_1'>" \
      "<input checked='checked' id='post_tag_ids_1' name='post[tag_ids][]' type='checkbox' value='1' />" \
      "Tag 1</label>" \
      "<label for='post_tag_ids_2'>" \
      "<input id='post_tag_ids_2' name='post[tag_ids][]' type='checkbox' value='2' />" \
      "Tag 2</label>" \
      "<label for='post_tag_ids_3'>" \
      "<input checked='checked' id='post_tag_ids_3' name='post[tag_ids][]' type='checkbox' value='3' />" \
      "Tag 3</label>" \
      "<input id='post_id' name='post[id]' type='hidden' value='1' autocomplete='off' />"
    end

    assert_dom_equal expected, @rendered
  end

  def test_form_with_namespace_and_with_collection_checkboxes
    post = Post.new
    def post.tag_ids; [1]; end
    collection = [[1, "Tag 1"]]

    form_for(post, namespace: "foo") do |f|
      concat f.collection_checkboxes(:tag_ids, collection, :first, :last)
    end

    expected = whole_form("/posts", "foo_new_post", "new_post") do
      "<input name='post[tag_ids][]' type='hidden' value='' autocomplete='off' />" \
      "<input checked='checked' id='foo_post_tag_ids_1' name='post[tag_ids][]' type='checkbox' value='1' />" \
      "<label for='foo_post_tag_ids_1'>Tag 1</label>"
    end

    assert_dom_equal expected, @rendered
  end

  def test_form_with_index_and_with_collection_checkboxes
    post = Post.new
    def post.tag_ids; [1]; end
    collection = [[1, "Tag 1"]]

    form_for(post, index: "1") do |f|
      concat f.collection_checkboxes(:tag_ids, collection, :first, :last)
    end

    expected = whole_form("/posts", "new_post", "new_post") do
      "<input name='post[1][tag_ids][]' type='hidden' value='' autocomplete='off' />" \
      "<input checked='checked' id='post_1_tag_ids_1' name='post[1][tag_ids][]' type='checkbox' value='1' />" \
      "<label for='post_1_tag_ids_1'>Tag 1</label>"
    end

    assert_dom_equal expected, @rendered
  end

  def test_form_for_with_persisted_to_model
    post_form = RecordForm.new(to_model: @post)

    form_for(post_form) { }

    expected = whole_form("/posts/123", "edit_post_123", "edit_post", method: :patch) { "" }

    assert_dom_equal expected, @rendered
  end

  def test_form_for_with_new_record_to_model
    post_form = RecordForm.new(to_model: Post.new)

    form_for(post_form) { }

    expected = whole_form("/posts", "new_post", "new_post", method: :post) { "" }

    assert_dom_equal expected, @rendered
  end

  def test_form_for_with_file_field_generate_multipart
    form_for(@post, html: { id: "create-post" }) do |f|
      concat f.file_field(:file)
    end

    expected = whole_form("/posts/123", "create-post", "edit_post", method: "patch", multipart: true) do
      "<input name='post[file]' type='file' id='post_file' />"
    end

    assert_dom_equal expected, @rendered
  end

  def test_fields_for_with_file_field_generate_multipart
    form_for(@post) do |f|
      concat f.fields_for(:comment, @post) { |c|
        concat c.file_field(:file)
      }
    end

    expected = whole_form("/posts/123", "edit_post_123", "edit_post", method: "patch", multipart: true) do
      "<input name='post[comment][file]' type='file' id='post_comment_file' />"
    end

    assert_dom_equal expected, @rendered
  end

  def test_form_for_with_format
    form_for(@post, format: :json, html: { id: "edit_post_123", class: "edit_post" }) do |f|
      concat f.label(:title)
    end

    expected = whole_form("/posts/123.json", "edit_post_123", "edit_post", method: "patch") do
      "<label for='post_title'>Title</label>"
    end

    assert_dom_equal expected, @rendered
  end

  def test_new_form_for_without_format
    form_for(@post, html: { id: "edit_post_123", class: "edit_post" }) do |f|
      concat f.label(:title)
    end

    expected = whole_form("/posts/123", "edit_post_123", "edit_post", method: "patch") do
      "<label for='post_title'>Title</label>"
    end

    assert_dom_equal expected, @rendered
  end

  def test_form_for_with_model_using_relative_model_naming
    blog_post = Blog::Post.new("And his name will be forty and four.", 44)

    form_for(blog_post) do |f|
      concat f.text_field :title
      concat f.submit("Edit post")
    end

    expected = whole_form("/posts/44", "edit_post_44", "edit_post", method: "patch") do
      "<input name='post[title]' type='text' id='post_title' value='And his name will be forty and four.' />" \
      "<input name='commit' data-disable-with='Edit post' type='submit' value='Edit post' />"
    end

    assert_dom_equal expected, @rendered
  end

  def test_form_for_with_symbol_as
    form_for(@post, as: "other_name", html: { id: "create-post" }) do |f|
      concat f.label(:title, class: "post_title")
      concat f.text_field(:title)
      concat f.textarea(:body)
      concat f.checkbox(:secret)
      concat f.submit("Create post")
    end

    expected = whole_form("/posts/123", "create-post", "edit_other_name", method: "patch") do
      "<label for='other_name_title' class='post_title'>Title</label>" \
      "<input name='other_name[title]' id='other_name_title' value='Hello World' type='text' />" \
      "<textarea name='other_name[body]' id='other_name_body'>\nBack to the hill and over it again!</textarea>" \
      "<input name='other_name[secret]' value='0' type='hidden' autocomplete='off' />" \
      "<input name='other_name[secret]' checked='checked' id='other_name_secret' value='1' type='checkbox' />" \
      "<input name='commit' value='Create post' data-disable-with='Create post' type='submit' />"
    end

    assert_dom_equal expected, @rendered
  end

  def test_form_tags_do_not_call_private_properties_on_form_object
    obj = Class.new do
      private
        def private_property
          raise "This method should not be called."
        end
    end.new

    form_for(obj, as: "other_name", url: "/", html: { id: "edit-other-name" }) do |f|
      assert_raise(NoMethodError) { f.hidden_field(:private_property) }
    end
  end

  def test_form_for_with_method_as_part_of_html_options
    form_for(@post, url: "/", html: { id: "create-post", method: :delete }) do |f|
      concat f.text_field(:title)
      concat f.textarea(:body)
      concat f.checkbox(:secret)
    end

    expected = whole_form("/", "create-post", "edit_post", method: "delete") do
      "<input name='post[title]' type='text' id='post_title' value='Hello World' />" \
      "<textarea name='post[body]' id='post_body'>\nBack to the hill and over it again!</textarea>" \
      "<input name='post[secret]' type='hidden' value='0' autocomplete='off' />" \
      "<input name='post[secret]' checked='checked' type='checkbox' id='post_secret' value='1' />"
    end

    assert_dom_equal expected, @rendered
  end

  def test_form_for_with_method
    form_for(@post, url: "/", method: :delete, html: { id: "create-post" }) do |f|
      concat f.text_field(:title)
      concat f.textarea(:body)
      concat f.checkbox(:secret)
    end

    expected = whole_form("/", "create-post", "edit_post", method: "delete") do
      "<input name='post[title]' type='text' id='post_title' value='Hello World' />" \
      "<textarea name='post[body]' id='post_body'>\nBack to the hill and over it again!</textarea>" \
      "<input name='post[secret]' type='hidden' value='0' autocomplete='off' />" \
      "<input name='post[secret]' checked='checked' type='checkbox' id='post_secret' value='1' />"
    end

    assert_dom_equal expected, @rendered
  end

  def test_form_for_with_search_field
    # Test case for bug which would emit an "object" attribute
    # when used with form_for using a search_field form helper
    form_for(Post.new, url: "/search", html: { id: "search-post", method: :get }) do |f|
      concat f.search_field(:title)
    end

    expected = whole_form("/search", "search-post", "new_post", method: "get") do
      "<input name='post[title]' type='search' id='post_title' />"
    end

    assert_dom_equal expected, @rendered
  end

  def test_form_for_with_remote
    form_for(@post, url: "/", remote: true, html: { id: "create-post", method: :patch }) do |f|
      concat f.text_field(:title)
      concat f.textarea(:body)
      concat f.checkbox(:secret)
    end

    expected = whole_form("/", "create-post", "edit_post", method: "patch", remote: true) do
      "<input name='post[title]' type='text' id='post_title' value='Hello World' />" \
      "<textarea name='post[body]' id='post_body'>\nBack to the hill and over it again!</textarea>" \
      "<input name='post[secret]' type='hidden' value='0' autocomplete='off' />" \
      "<input name='post[secret]' checked='checked' type='checkbox' id='post_secret' value='1' />"
    end

    assert_dom_equal expected, @rendered
  end

  def test_form_for_enforce_utf8_true
    form_for(:post, enforce_utf8: true) do |f|
      concat f.text_field(:title)
    end

    expected = whole_form("/", nil, nil, enforce_utf8: true) do
      "<input name='post[title]' type='text' id='post_title' value='Hello World' />"
    end

    assert_dom_equal expected, @rendered
  end

  def test_form_for_enforce_utf8_false
    form_for(:post, enforce_utf8: false) do |f|
      concat f.text_field(:title)
    end

    expected = whole_form("/", nil, nil, enforce_utf8: false) do
      "<input name='post[title]' type='text' id='post_title' value='Hello World' />"
    end

    assert_dom_equal expected, @rendered
  end

  def test_form_for_default_enforce_utf8_false
    with_default_enforce_utf8 false do
      form_for(:post) do |f|
        concat f.text_field(:title)
      end

      expected = whole_form("/", nil, nil, enforce_utf8: false) do
        "<input name='post[title]' type='text' id='post_title' value='Hello World' />"
      end

      assert_dom_equal expected, @rendered
    end
  end

  def test_form_for_default_enforce_utf8_true
    with_default_enforce_utf8 true do
      form_for(:post) do |f|
        concat f.text_field(:title)
      end

      expected = whole_form("/", nil, nil, enforce_utf8: true) do
        "<input name='post[title]' type='text' id='post_title' value='Hello World' />"
      end

      assert_dom_equal expected, @rendered
    end
  end

  def test_form_for_with_remote_in_html
    form_for(@post, url: "/", html: { remote: true, id: "create-post", method: :patch }) do |f|
      concat f.text_field(:title)
      concat f.textarea(:body)
      concat f.checkbox(:secret)
    end

    expected = whole_form("/", "create-post", "edit_post", method: "patch", remote: true) do
      "<input name='post[title]' type='text' id='post_title' value='Hello World' />" \
      "<textarea name='post[body]' id='post_body'>\nBack to the hill and over it again!</textarea>" \
      "<input name='post[secret]' type='hidden' value='0' autocomplete='off' />" \
      "<input name='post[secret]' checked='checked' type='checkbox' id='post_secret' value='1' />"
    end

    assert_dom_equal expected, @rendered
  end

  def test_form_for_with_remote_without_html
    @post.persisted = false
    @post.stub(:to_key, nil) do
      form_for(@post, remote: true) do |f|
        concat f.text_field(:title)
        concat f.textarea(:body)
        concat f.checkbox(:secret)
      end

      expected = whole_form("/posts", "new_post", "new_post", remote: true) do
        "<input name='post[title]' type='text' id='post_title' value='Hello World' />" \
        "<textarea name='post[body]' id='post_body'>\nBack to the hill and over it again!</textarea>" \
        "<input name='post[secret]' type='hidden' value='0' autocomplete='off' />" \
        "<input name='post[secret]' checked='checked' type='checkbox' id='post_secret' value='1' />"
      end

      assert_dom_equal expected, @rendered
    end
  end

  def test_form_for_without_object
    form_for(:post, html: { id: "create-post" }) do |f|
      concat f.text_field(:title)
      concat f.textarea(:body)
      concat f.checkbox(:secret)
    end

    expected = whole_form("/", "create-post") do
      "<input name='post[title]' type='text' id='post_title' value='Hello World' />" \
      "<textarea name='post[body]' id='post_body'>\nBack to the hill and over it again!</textarea>" \
      "<input name='post[secret]' type='hidden' value='0' autocomplete='off' />" \
      "<input name='post[secret]' checked='checked' type='checkbox' id='post_secret' value='1' />"
    end

    assert_dom_equal expected, @rendered
  end

  def test_form_for_with_index
    form_for(@post, as: "post[]") do |f|
      concat f.label(:title)
      concat f.text_field(:title)
      concat f.textarea(:body)
      concat f.checkbox(:secret)
    end

    expected = whole_form("/posts/123", "edit_post[]", "edit_post[]", method: "patch") do
      "<label for='post_123_title'>Title</label>" \
      "<input name='post[123][title]' type='text' id='post_123_title' value='Hello World' />" \
      "<textarea name='post[123][body]' id='post_123_body'>\nBack to the hill and over it again!</textarea>" \
      "<input name='post[123][secret]' type='hidden' value='0' autocomplete='off' />" \
      "<input name='post[123][secret]' checked='checked' type='checkbox' id='post_123_secret' value='1' />"
    end

    assert_dom_equal expected, @rendered
  end

  def test_form_for_with_nil_index_option_override
    form_for(@post, as: "post[]", index: nil) do |f|
      concat f.text_field(:title)
      concat f.textarea(:body)
      concat f.checkbox(:secret)
    end

    expected = whole_form("/posts/123", "edit_post[]", "edit_post[]", method: "patch") do
      "<input name='post[][title]' type='text' id='post__title' value='Hello World' />" \
      "<textarea name='post[][body]' id='post__body'>\nBack to the hill and over it again!</textarea>" \
      "<input name='post[][secret]' type='hidden' value='0' autocomplete='off' />" \
      "<input name='post[][secret]' checked='checked' type='checkbox' id='post__secret' value='1' />"
    end

    assert_dom_equal expected, @rendered
  end

  def test_form_for_label_error_wrapping
    form_for(@post) do |f|
      concat f.label(:author_name, class: "label")
      concat f.text_field(:author_name)
      concat f.submit("Create post")
    end

    expected = whole_form("/posts/123", "edit_post_123", "edit_post", method: "patch") do
      "<div class='field_with_errors'><label for='post_author_name' class='label'>Author name</label></div>" \
      "<div class='field_with_errors'><input name='post[author_name]' type='text' id='post_author_name' value='' /></div>" \
      "<input name='commit' data-disable-with='Create post' type='submit' value='Create post' />"
    end

    assert_dom_equal expected, @rendered
  end

  def test_form_for_label_error_wrapping_without_conventional_instance_variable
    post = remove_instance_variable :@post

    form_for(post) do |f|
      concat f.label(:author_name, class: "label")
      concat f.text_field(:author_name)
      concat f.submit("Create post")
    end

    expected = whole_form("/posts/123", "edit_post_123", "edit_post", method: "patch") do
      "<div class='field_with_errors'><label for='post_author_name' class='label'>Author name</label></div>" \
      "<div class='field_with_errors'><input name='post[author_name]' type='text' id='post_author_name' value='' /></div>" \
      "<input name='commit' data-disable-with='Create post' type='submit' value='Create post' />"
    end

    assert_dom_equal expected, @rendered
  end

  def test_form_for_label_error_wrapping_block_and_non_block_versions
    form_for(@post) do |f|
      concat f.label(:author_name, "Name", class: "label")
      concat f.label(:author_name, class: "label") { "Name" }
    end

    expected = whole_form("/posts/123", "edit_post_123", "edit_post", method: "patch") do
      "<div class='field_with_errors'><label for='post_author_name' class='label'>Name</label></div>" \
      "<div class='field_with_errors'><label for='post_author_name' class='label'>Name</label></div>"
    end

    assert_dom_equal expected, @rendered
  end

  def test_form_for_with_namespace
    form_for(@post, namespace: "namespace") do |f|
      concat f.text_field(:title)
      concat f.textarea(:body)
      concat f.checkbox(:secret)
    end

    expected = whole_form("/posts/123", "namespace_edit_post_123", "edit_post", method: "patch") do
      "<input name='post[title]' type='text' id='namespace_post_title' value='Hello World' />" \
      "<textarea name='post[body]' id='namespace_post_body'>\nBack to the hill and over it again!</textarea>" \
      "<input name='post[secret]' type='hidden' value='0' autocomplete='off' />" \
      "<input name='post[secret]' checked='checked' type='checkbox' id='namespace_post_secret' value='1' />"
    end

    assert_dom_equal expected, @rendered
  end

  def test_form_for_with_namespace_with_date_select
    form_for(@post, namespace: "namespace") do |f|
      concat f.date_select(:written_on)
    end

    assert_select "select#namespace_post_written_on_1i"
  end

  def test_form_for_with_namespace_with_label
    form_for(@post, namespace: "namespace") do |f|
      concat f.label(:title)
      concat f.text_field(:title)
    end

    expected = whole_form("/posts/123", "namespace_edit_post_123", "edit_post", method: "patch") do
      "<label for='namespace_post_title'>Title</label>" \
      "<input name='post[title]' type='text' id='namespace_post_title' value='Hello World' />"
    end

    assert_dom_equal expected, @rendered
  end

  def test_form_for_with_namespace_with_custom_label_for
    form_for(@post, namespace: "namespace") do |f|
      concat f.label(:title, for: "my_title")
      concat f.text_field(:title, id: "my_title")
    end

    expected = whole_form("/posts/123", "namespace_edit_post_123", "edit_post", method: "patch") do
      "<label for='namespace_my_title'>Title</label>" \
      "<input name='post[title]' type='text' id='namespace_my_title' value='Hello World' />"
    end

    assert_dom_equal expected, @rendered
  end

  def test_form_for_with_namespace_and_as_option
    form_for(@post, namespace: "namespace", as: "custom_name") do |f|
      concat f.text_field(:title)
    end

    expected = whole_form("/posts/123", "namespace_edit_custom_name", "edit_custom_name", method: "patch") do
      "<input id='namespace_custom_name_title' name='custom_name[title]' type='text' value='Hello World' />"
    end

    assert_dom_equal expected, @rendered
  end

  def test_two_form_for_with_namespace
    form_for(@post, namespace: "namespace_1") do |f|
      concat f.label(:title)
      concat f.text_field(:title)
    end

    expected_1 = whole_form("/posts/123", "namespace_1_edit_post_123", "edit_post", method: "patch") do
      "<label for='namespace_1_post_title'>Title</label>" \
      "<input name='post[title]' type='text' id='namespace_1_post_title' value='Hello World' />"
    end

    assert_dom_equal expected_1, @rendered

    form_for(@post, namespace: "namespace_2") do |f|
      concat f.label(:title)
      concat f.text_field(:title)
    end

    expected_2 = whole_form("/posts/123", "namespace_2_edit_post_123", "edit_post", method: "patch") do
      "<label for='namespace_2_post_title'>Title</label>" \
      "<input name='post[title]' type='text' id='namespace_2_post_title' value='Hello World' />"
    end

    assert_dom_equal expected_2, @rendered
  end

  def test_fields_for_with_namespace
    @comment.body = "Hello World"
    form_for(@post, namespace: "namespace") do |f|
      concat f.text_field(:title)
      concat f.textarea(:body)
      concat f.fields_for(@comment) { |c|
        concat c.text_field(:body)
      }
    end

    expected = whole_form("/posts/123", "namespace_edit_post_123", "edit_post", method: "patch") do
      "<input name='post[title]' type='text' id='namespace_post_title' value='Hello World' />" \
      "<textarea name='post[body]' id='namespace_post_body'>\nBack to the hill and over it again!</textarea>" \
      "<input name='post[comment][body]' type='text' id='namespace_post_comment_body' value='Hello World' />"
    end

    assert_dom_equal expected, @rendered
  end

  def test_submit_with_object_as_new_record_and_locale_strings
    I18n.with_locale :submit do
      @post.persisted = false
      @post.stub(:to_key, nil) do
        form_for(@post) do |f|
          concat f.submit
        end

        expected = whole_form("/posts", "new_post", "new_post") do
          "<input name='commit' data-disable-with='Create Post' type='submit' value='Create Post' />"
        end

        assert_dom_equal expected, @rendered
      end
    end
  end

  def test_submit_with_object_as_existing_record_and_locale_strings
    I18n.with_locale :submit do
      form_for(@post) do |f|
        concat f.submit
      end

      expected = whole_form("/posts/123", "edit_post_123", "edit_post", method: "patch") do
        "<input name='commit' data-disable-with='Confirm Post changes' type='submit' value='Confirm Post changes' />"
      end

      assert_dom_equal expected, @rendered
    end
  end

  def test_submit_without_object_and_locale_strings
    I18n.with_locale :submit do
      form_for(:post) do |f|
        concat f.submit class: "extra"
      end

      expected = whole_form do
        "<input name='commit' class='extra' data-disable-with='Save changes' type='submit' value='Save changes' />"
      end

      assert_dom_equal expected, @rendered
    end
  end

  def test_submit_with_object_which_is_overwritten_by_as_option
    I18n.with_locale :submit do
      form_for(@post, as: :another_post) do |f|
        concat f.submit
      end

      expected = whole_form("/posts/123", "edit_another_post", "edit_another_post", method: "patch") do
        "<input name='commit' data-disable-with='Update your Post' type='submit' value='Update your Post' />"
      end

      assert_dom_equal expected, @rendered
    end
  end

  def test_submit_with_object_which_is_namespaced
    blog_post = Blog::Post.new("And his name will be forty and four.", 44)
    I18n.with_locale :submit do
      form_for(blog_post) do |f|
        concat f.submit
      end

      expected = whole_form("/posts/44", "edit_post_44", "edit_post", method: "patch") do
        "<input name='commit' data-disable-with='Update your Post' type='submit' value='Update your Post' />"
      end

      assert_dom_equal expected, @rendered
    end
  end

  def test_button_with_method_name
    form_for(@post) do |f|
      concat f.button(:secret, value: true)
    end

    expected = whole_form("/posts/123", "edit_post_123", "edit_post", method: "patch") do
      %(<button type="submit" id="post_secret" name="post[secret]" value="true">Update Post</button>)
    end

    assert_dom_equal expected, @rendered
  end

  def test_button_with_method_name_and_attributes
    form_for(@post) do |f|
      concat f.button(:secret, value: true, id: "not_generated", name: "post[not_generated]")
    end

    expected = whole_form("/posts/123", "edit_post_123", "edit_post", method: "patch") do
      %(<button type="submit" id="not_generated" name="post[not_generated]" value="true">Update Post</button>)
    end

    assert_dom_equal expected, @rendered
  end

  def test_button_with_method_name_and_block
    form_for(@post) do |f|
      concat f.button(:secret, value: true) { "Update secret Post" }
    end

    expected = whole_form("/posts/123", "edit_post_123", "edit_post", method: "patch") do
      %(<button type="submit" id="post_secret" name="post[secret]" value="true">Update secret Post</button>)
    end

    assert_dom_equal expected, @rendered
  end

  def test_button_with_get_formmethod_attribute
    form_for(@post, as: :another_post) do |f|
      concat f.button "GET", formmethod: :get
    end

    expected = whole_form("/posts/123", "edit_another_post", "edit_another_post", method: "patch") do
      "<button type='submit' formmethod='get' name='button'>GET</button>"
    end

    assert_dom_equal expected, @rendered
  end

  def test_button_with_post_formmethod_attribute
    form_for(@post, as: :another_post) do |f|
      concat f.button "POST", formmethod: :post
    end

    expected = whole_form("/posts/123", "edit_another_post", "edit_another_post", method: "patch") do
      "<button type='submit' formmethod='post' name='button'>POST</button>"
    end

    assert_dom_equal expected, @rendered
  end

  def test_button_with_other_formmethod_attribute
    form_for(@post, as: :another_post) do |f|
      concat f.button "Delete", formmethod: :delete
    end

    expected = whole_form("/posts/123", "edit_another_post", "edit_another_post", method: "patch") do
      "<button type='submit' formmethod='post' name='_method' value='delete'>Delete</button>"
    end

    assert_dom_equal expected, @rendered
  end

  def test_button_with_other_formmethod_attribute_and_name
    form_for(@post, as: :another_post) do |f|
      concat f.button "Delete", formmethod: :delete, name: "existing"
    end

    expected = whole_form("/posts/123", "edit_another_post", "edit_another_post", method: "patch") do
      "<button type='submit' formmethod='delete' name='existing'>Delete</button>"
    end

    assert_dom_equal expected, @rendered
  end

  def test_button_with_other_formmethod_attribute_and_value
    form_for(@post, as: :another_post) do |f|
      concat f.button "Delete", formmethod: :delete, value: "existing"
    end

    expected = whole_form("/posts/123", "edit_another_post", "edit_another_post", method: "patch") do
      "<button type='submit' formmethod='delete' name='button' value='existing'>Delete</button>"
    end

    assert_dom_equal expected, @rendered
  end

  def test_button_with_hash_value_keeps_explicit_options
    form_for(@post) do |f|
      concat f.button({ "data-x" => "1" }, class: "special")
      concat f.button(form: "the_form")
    end

    expected = whole_form("/posts/123", "edit_post_123", "edit_post", method: "patch") do
      %(<button name="button" type="submit" class="special">#{ERB::Util.html_escape({ "data-x" => "1" }.to_s)}</button>) +
      %(<button name="button" type="submit" form="the_form">Update Post</button>)
    end

    assert_dom_equal expected, @rendered
  end

  def test_submit_with_hash_value_keeps_explicit_options
    form_for(@post) do |f|
      concat f.submit({ "data-x" => "1" }, class: "special")
    end

    expected = whole_form("/posts/123", "edit_post_123", "edit_post", method: "patch") do
      %(<input type="submit" name="commit" value-data-x="1" class="special" data-disable-with="#{ERB::Util.html_escape({ "data-x" => "1" }.to_s)}" />)
    end

    assert_dom_equal expected, @rendered
  end

  def test_nested_fields_for
    @comment.body = "Hello World"
    form_for(@post) do |f|
      concat f.fields_for(@comment) { |c|
        concat c.text_field(:body)
      }
    end

    expected = whole_form("/posts/123", "edit_post_123", "edit_post", method: "patch") do
      "<input name='post[comment][body]' type='text' id='post_comment_body' value='Hello World' />"
    end

    assert_dom_equal expected, @rendered
  end

  def test_nested_fields_for_field_id
    form_for(@post) do |form|
      concat form.fields_for(:comment_attributes, @comment) { |c|
        concat c.field_id(:body)
      }
    end

    expected = whole_form("/posts/123", "edit_post_123", "edit_post", method: "patch") do
      "post_comment_attributes_body"
    end

    assert_dom_equal expected, @rendered
  end

  def test_nested_fields_for_field_id_with_index_override
    form_for(@post) do |form|
      concat form.fields_for(:comment_attributes, @comment, index: 1) { |c|
        concat c.field_id(:body)
      }
    end

    expected = whole_form("/posts/123", "edit_post_123", "edit_post", method: "patch") do
      "post_comment_attributes_1_body"
    end

    assert_dom_equal expected, @rendered
  end

  def test_deep_nested_fields_for
    @comment.save
    form_for(:posts) do |f|
      f.fields_for("post[]", @post) do |f2|
        f2.text_field(:id)
        @post.comments.each do |comment|
          concat f2.fields_for("comment[]", comment) { |c|
            concat c.text_field(:name)
          }
        end
      end
    end

    expected = whole_form do
      "<input name='posts[post][0][comment][1][name]' type='text' id='posts_post_0_comment_1_name' value='comment #1' />"
    end

    assert_dom_equal expected, @rendered
  end

  def test_nested_fields_for_with_nested_collections
    form_for(@post, as: "post[]") do |f|
      concat f.text_field(:title)
      concat f.fields_for("comment[]", @comment) { |c|
        concat c.text_field(:name)
      }
      concat f.text_field(:body)
    end

    expected = whole_form("/posts/123", "edit_post[]", "edit_post[]", method: "patch") do
      "<input name='post[123][title]' type='text' id='post_123_title' value='Hello World' />" \
      "<input name='post[123][comment][][name]' type='text' id='post_123_comment__name' value='new comment' />" \
      "<input name='post[123][body]' type='text' id='post_123_body' value='Back to the hill and over it again!' />"
    end

    assert_dom_equal expected, @rendered
  end

  def test_nested_fields_for_with_index_and_parent_fields
    form_for(@post, index: 1) do |c|
      concat c.text_field(:title)
      concat c.fields_for("comment", @comment, index: 1) { |r|
        concat r.text_field(:name)
      }
    end

    expected = whole_form("/posts/123", "edit_post_123", "edit_post", method: "patch") do
      "<input name='post[1][title]' type='text' id='post_1_title' value='Hello World' />" \
      "<input name='post[1][comment][1][name]' type='text' id='post_1_comment_1_name' value='new comment' />"
    end

    assert_dom_equal expected, @rendered
  end

  def test_form_for_with_index_and_nested_fields_for
    @rendered = form_for(@post, index: 1) do |f|
      concat f.fields_for(:comment, @post) { |c|
        concat c.text_field(:title)
      }
    end

    expected = whole_form("/posts/123", "edit_post_123", "edit_post", method: "patch") do
      "<input name='post[1][comment][title]' type='text' id='post_1_comment_title' value='Hello World' />"
    end

    assert_dom_equal expected, @rendered
  end

  def test_nested_fields_for_with_index_on_both
    form_for(@post, index: 1) do |f|
      concat f.fields_for(:comment, @post, index: 5) { |c|
        concat c.text_field(:title)
      }
    end

    expected = whole_form("/posts/123", "edit_post_123", "edit_post", method: "patch") do
      "<input name='post[1][comment][5][title]' type='text' id='post_1_comment_5_title' value='Hello World' />"
    end

    assert_dom_equal expected, @rendered
  end

  def test_nested_fields_for_with_auto_index
    form_for(@post, as: "post[]") do |f|
      concat f.fields_for(:comment, @post) { |c|
        concat c.text_field(:title)
      }
    end

    expected = whole_form("/posts/123", "edit_post[]", "edit_post[]", method: "patch") do
      "<input name='post[123][comment][title]' type='text' id='post_123_comment_title' value='Hello World' />"
    end

    assert_dom_equal expected, @rendered
  end

  def test_nested_fields_for_with_index_radio_button
    form_for(@post) do |f|
      concat f.fields_for(:comment, @post, index: 5) { |c|
        concat c.radio_button(:title, "hello")
      }
    end

    expected = whole_form("/posts/123", "edit_post_123", "edit_post", method: "patch") do
      "<input name='post[comment][5][title]' type='radio' id='post_comment_5_title_hello' value='hello' />"
    end

    assert_dom_equal expected, @rendered
  end

  def test_nested_fields_for_with_auto_index_on_both
    form_for(@post, as: "post[]") do |f|
      concat f.fields_for("comment[]", @post) { |c|
        concat c.text_field(:title)
      }
    end

    expected = whole_form("/posts/123", "edit_post[]", "edit_post[]", method: "patch") do
      "<input name='post[123][comment][123][title]' type='text' id='post_123_comment_123_title' value='Hello World' />"
    end

    assert_dom_equal expected, @rendered
  end

  def test_nested_fields_for_with_index_and_auto_index
    form_for(@post, as: "post[]") do |f|
      concat f.fields_for(:comment, @post, index: 5) { |c|
        concat c.text_field(:title)
      }
    end

    expected = whole_form("/posts/123", "edit_post[]", "edit_post[]", method: "patch") do
      "<input name='post[123][comment][5][title]' type='text' id='post_123_comment_5_title' value='Hello World' />"
    end
    assert_dom_equal expected, @rendered

    form_for(@post, as: :post, index: 1) do |f|
      concat f.fields_for("comment[]", @post) { |c|
        concat c.text_field(:title)
      }
    end

    expected = whole_form("/posts/123", "edit_post", "edit_post", method: "patch") do
      "<input name='post[1][comment][123][title]' type='text' id='post_1_comment_123_title' value='Hello World' />"
    end

    assert_dom_equal expected, @rendered
  end

  def test_nested_fields_for_with_a_new_record_on_a_nested_attributes_one_to_one_association
    @post.author = Author.new

    form_for(@post) do |f|
      concat f.text_field(:title)
      concat f.fields_for(:author) { |af|
        concat af.text_field(:name)
      }
    end

    expected = whole_form("/posts/123", "edit_post_123", "edit_post", method: "patch") do
      '<input name="post[title]" type="text" id="post_title" value="Hello World" />' \
        '<input id="post_author_attributes_name" name="post[author_attributes][name]" type="text" value="new author" />'
    end

    assert_dom_equal expected, @rendered
  end

  def test_nested_fields_for_with_explicitly_passed_object_on_a_nested_attributes_one_to_one_association
    form_for(@post) do |f|
      f.fields_for(:author, Author.new(123)) do |af|
        assert_not_nil af.object
        assert_equal 123, af.object.id
      end
    end
  end

  def test_nested_fields_for_with_an_existing_record_on_a_nested_attributes_one_to_one_association
    @post.author = Author.new(321)

    form_for(@post) do |f|
      concat f.text_field(:title)
      concat f.fields_for(:author) { |af|
        concat af.text_field(:name)
      }
    end

    expected = whole_form("/posts/123", "edit_post_123", "edit_post", method: "patch") do
      '<input name="post[title]" type="text" id="post_title" value="Hello World" />' \
      '<input id="post_author_attributes_name" name="post[author_attributes][name]" type="text" value="author #321" />' \
      '<input id="post_author_attributes_id" name="post[author_attributes][id]" type="hidden" value="321" autocomplete="off" />'
    end

    assert_dom_equal expected, @rendered
  end

  def test_nested_fields_for_with_an_existing_record_on_a_nested_attributes_one_to_one_association_using_erb_and_inline_block
    @post.author = Author.new(321)

    form_for(@post) do |f|
      concat f.text_field(:title)
      concat f.fields_for(:author) { |af|
        af.text_field(:name)
      }
    end

    expected = whole_form("/posts/123", "edit_post_123", "edit_post", method: "patch") do
      '<input name="post[title]" type="text" id="post_title" value="Hello World" />' \
      '<input id="post_author_attributes_name" name="post[author_attributes][name]" type="text" value="author #321" />' \
      '<input id="post_author_attributes_id" name="post[author_attributes][id]" type="hidden" value="321" autocomplete="off" />'
    end

    assert_dom_equal expected, @rendered
  end

  def test_nested_fields_for_with_an_existing_record_on_a_nested_attributes_one_to_one_association_with_disabled_hidden_id
    @post.author = Author.new(321)

    form_for(@post) do |f|
      concat f.text_field(:title)
      concat f.fields_for(:author, include_id: false) { |af|
        af.text_field(:name)
      }
    end

    expected = whole_form("/posts/123", "edit_post_123", "edit_post", method: "patch") do
      '<input name="post[title]" type="text" id="post_title" value="Hello World" />' \
      '<input id="post_author_attributes_name" name="post[author_attributes][name]" type="text" value="author #321" />'
    end

    assert_dom_equal expected, @rendered
  end

  def test_nested_fields_for_with_an_existing_record_on_a_nested_attributes_one_to_one_association_with_disabled_hidden_id_inherited
    @post.author = Author.new(321)

    form_for(@post, include_id: false) do |f|
      concat f.text_field(:title)
      concat f.fields_for(:author) { |af|
        af.text_field(:name)
      }
    end

    expected = whole_form("/posts/123", "edit_post_123", "edit_post", method: "patch") do
      '<input name="post[title]" type="text" id="post_title" value="Hello World" />' \
      '<input id="post_author_attributes_name" name="post[author_attributes][name]" type="text" value="author #321" />'
    end

    assert_dom_equal expected, @rendered
  end

  def test_nested_fields_for_with_an_existing_record_on_a_nested_attributes_one_to_one_association_with_disabled_hidden_id_override
    @post.author = Author.new(321)

    form_for(@post, include_id: false) do |f|
      concat f.text_field(:title)
      concat f.fields_for(:author, include_id: true) { |af|
        af.text_field(:name)
      }
    end

    expected = whole_form("/posts/123", "edit_post_123", "edit_post", method: "patch") do
      '<input name="post[title]" type="text" id="post_title" value="Hello World" />' \
      '<input id="post_author_attributes_name" name="post[author_attributes][name]" type="text" value="author #321" />' \
      '<input id="post_author_attributes_id" name="post[author_attributes][id]" type="hidden" value="321" autocomplete="off" />'
    end

    assert_dom_equal expected, @rendered
  end

  def test_nested_fields_for_with_existing_records_on_a_nested_attributes_one_to_one_association_with_explicit_hidden_field_placement
    @post.author = Author.new(321)

    form_for(@post) do |f|
      concat f.text_field(:title)
      concat f.fields_for(:author) { |af|
        concat af.hidden_field(:id)
        concat af.text_field(:name)
      }
    end

    expected = whole_form("/posts/123", "edit_post_123", "edit_post", method: "patch") do
      '<input name="post[title]" type="text" id="post_title" value="Hello World" />' \
      '<input id="post_author_attributes_id" name="post[author_attributes][id]" type="hidden" value="321" autocomplete="off" />' \
      '<input id="post_author_attributes_name" name="post[author_attributes][name]" type="text" value="author #321" />'
    end

    assert_dom_equal expected, @rendered
  end

  def test_nested_fields_for_with_existing_records_on_a_nested_attributes_collection_association
    @post.comments = Array.new(2) { |id| Comment.new(id + 1) }

    form_for(@post) do |f|
      concat f.text_field(:title)
      @post.comments.each do |comment|
        concat f.fields_for(:comments, comment) { |cf|
          concat cf.text_field(:name)
        }
      end
    end

    expected = whole_form("/posts/123", "edit_post_123", "edit_post", method: "patch") do
      '<input name="post[title]" type="text" id="post_title" value="Hello World" />' \
      '<input id="post_comments_attributes_0_name" name="post[comments_attributes][0][name]" type="text" value="comment #1" />' \
      '<input id="post_comments_attributes_0_id" name="post[comments_attributes][0][id]" type="hidden" value="1" autocomplete="off" />' \
      '<input id="post_comments_attributes_1_name" name="post[comments_attributes][1][name]" type="text" value="comment #2" />' \
      '<input id="post_comments_attributes_1_id" name="post[comments_attributes][1][id]" type="hidden" value="2" autocomplete="off" />'
    end

    assert_dom_equal expected, @rendered
  end

  def test_nested_fields_for_with_existing_records_on_a_nested_attributes_collection_association_with_disabled_hidden_id
    @post.comments = Array.new(2) { |id| Comment.new(id + 1) }
    @post.author = Author.new(321)

    form_for(@post) do |f|
      concat f.text_field(:title)
      concat f.fields_for(:author) { |af|
        concat af.text_field(:name)
      }
      @post.comments.each do |comment|
        concat f.fields_for(:comments, comment, include_id: false) { |cf|
          concat cf.text_field(:name)
        }
      end
    end

    expected = whole_form("/posts/123", "edit_post_123", "edit_post", method: "patch") do
      '<input name="post[title]" type="text" id="post_title" value="Hello World" />' \
      '<input id="post_author_attributes_name" name="post[author_attributes][name]" type="text" value="author #321" />' \
      '<input id="post_author_attributes_id" name="post[author_attributes][id]" type="hidden" value="321" autocomplete="off" />' \
      '<input id="post_comments_attributes_0_name" name="post[comments_attributes][0][name]" type="text" value="comment #1" />' \
      '<input id="post_comments_attributes_1_name" name="post[comments_attributes][1][name]" type="text" value="comment #2" />'
    end

    assert_dom_equal expected, @rendered
  end

  def test_nested_fields_for_with_existing_records_on_a_nested_attributes_collection_association_with_disabled_hidden_id_inherited
    @post.comments = Array.new(2) { |id| Comment.new(id + 1) }
    @post.author = Author.new(321)

    form_for(@post, include_id: false) do |f|
      concat f.text_field(:title)
      concat f.fields_for(:author) { |af|
        concat af.text_field(:name)
      }
      @post.comments.each do |comment|
        concat f.fields_for(:comments, comment) { |cf|
          concat cf.text_field(:name)
        }
      end
    end

    expected = whole_form("/posts/123", "edit_post_123", "edit_post", method: "patch") do
      '<input name="post[title]" type="text" id="post_title" value="Hello World" />' \
      '<input id="post_author_attributes_name" name="post[author_attributes][name]" type="text" value="author #321" />' \
      '<input id="post_comments_attributes_0_name" name="post[comments_attributes][0][name]" type="text" value="comment #1" />' \
      '<input id="post_comments_attributes_1_name" name="post[comments_attributes][1][name]" type="text" value="comment #2" />'
    end

    assert_dom_equal expected, @rendered
  end

  def test_nested_fields_for_with_existing_records_on_a_nested_attributes_collection_association_with_disabled_hidden_id_override
    @post.comments = Array.new(2) { |id| Comment.new(id + 1) }
    @post.author = Author.new(321)

    form_for(@post, include_id: false) do |f|
      concat f.text_field(:title)
      concat f.fields_for(:author, include_id: true) { |af|
        concat af.text_field(:name)
      }
      @post.comments.each do |comment|
        concat f.fields_for(:comments, comment) { |cf|
          concat cf.text_field(:name)
        }
      end
    end

    expected = whole_form("/posts/123", "edit_post_123", "edit_post", method: "patch") do
      '<input name="post[title]" type="text" id="post_title" value="Hello World" />' \
      '<input id="post_author_attributes_name" name="post[author_attributes][name]" type="text" value="author #321" />' \
      '<input id="post_author_attributes_id" name="post[author_attributes][id]" type="hidden" value="321" autocomplete="off" />' \
      '<input id="post_comments_attributes_0_name" name="post[comments_attributes][0][name]" type="text" value="comment #1" />' \
      '<input id="post_comments_attributes_1_name" name="post[comments_attributes][1][name]" type="text" value="comment #2" />'
    end

    assert_dom_equal expected, @rendered
  end

  def test_nested_fields_for_with_existing_records_on_a_nested_attributes_collection_association_using_erb_and_inline_block
    @post.comments = Array.new(2) { |id| Comment.new(id + 1) }

    form_for(@post) do |f|
      concat f.text_field(:title)
      @post.comments.each do |comment|
        concat f.fields_for(:comments, comment) { |cf|
          cf.text_field(:name)
        }
      end
    end

    expected = whole_form("/posts/123", "edit_post_123", "edit_post", method: "patch") do
      '<input name="post[title]" type="text" id="post_title" value="Hello World" />' \
      '<input id="post_comments_attributes_0_name" name="post[comments_attributes][0][name]" type="text" value="comment #1" />' \
      '<input id="post_comments_attributes_0_id" name="post[comments_attributes][0][id]" type="hidden" value="1" autocomplete="off" />' \
      '<input id="post_comments_attributes_1_name" name="post[comments_attributes][1][name]" type="text" value="comment #2" />' \
      '<input id="post_comments_attributes_1_id" name="post[comments_attributes][1][id]" type="hidden" value="2" autocomplete="off" />'
    end

    assert_dom_equal expected, @rendered
  end

  def test_nested_fields_for_with_existing_records_on_a_nested_attributes_collection_association_with_explicit_hidden_field_placement
    @post.comments = Array.new(2) { |id| Comment.new(id + 1) }

    form_for(@post) do |f|
      concat f.text_field(:title)
      @post.comments.each do |comment|
        concat f.fields_for(:comments, comment) { |cf|
          concat cf.hidden_field(:id)
          concat cf.text_field(:name)
        }
      end
    end

    expected = whole_form("/posts/123", "edit_post_123", "edit_post", method: "patch") do
      '<input name="post[title]" type="text" id="post_title" value="Hello World" />' \
      '<input id="post_comments_attributes_0_id" name="post[comments_attributes][0][id]" type="hidden" value="1" autocomplete="off" />' \
      '<input id="post_comments_attributes_0_name" name="post[comments_attributes][0][name]" type="text" value="comment #1" />' \
      '<input id="post_comments_attributes_1_id" name="post[comments_attributes][1][id]" type="hidden" value="2" autocomplete="off" />' \
      '<input id="post_comments_attributes_1_name" name="post[comments_attributes][1][name]" type="text" value="comment #2" />'
    end

    assert_dom_equal expected, @rendered
  end

  def test_nested_fields_for_with_new_records_on_a_nested_attributes_collection_association
    @post.comments = [Comment.new, Comment.new]

    form_for(@post) do |f|
      concat f.text_field(:title)
      @post.comments.each do |comment|
        concat f.fields_for(:comments, comment) { |cf|
          concat cf.text_field(:name)
        }
      end
    end

    expected = whole_form("/posts/123", "edit_post_123", "edit_post", method: "patch") do
      '<input name="post[title]" type="text" id="post_title" value="Hello World" />' \
      '<input id="post_comments_attributes_0_name" name="post[comments_attributes][0][name]" type="text" value="new comment" />' \
      '<input id="post_comments_attributes_1_name" name="post[comments_attributes][1][name]" type="text" value="new comment" />'
    end

    assert_dom_equal expected, @rendered
  end

  def test_nested_fields_for_with_existing_and_new_records_on_a_nested_attributes_collection_association
    @post.comments = [Comment.new(321), Comment.new]

    form_for(@post) do |f|
      concat f.text_field(:title)
      @post.comments.each do |comment|
        concat f.fields_for(:comments, comment) { |cf|
          concat cf.text_field(:name)
        }
      end
    end

    expected = whole_form("/posts/123", "edit_post_123", "edit_post", method: "patch") do
      '<input name="post[title]" type="text" id="post_title" value="Hello World" />' \
      '<input id="post_comments_attributes_0_name" name="post[comments_attributes][0][name]" type="text" value="comment #321" />' \
      '<input id="post_comments_attributes_0_id" name="post[comments_attributes][0][id]" type="hidden" value="321" autocomplete="off" />' \
      '<input id="post_comments_attributes_1_name" name="post[comments_attributes][1][name]" type="text" value="new comment" />'
    end

    assert_dom_equal expected, @rendered
  end

  def test_nested_fields_for_with_an_empty_supplied_attributes_collection
    form_for(@post) do |f|
      concat f.text_field(:title)
      f.fields_for(:comments, []) do |cf|
        concat cf.text_field(:name)
      end
    end

    expected = whole_form("/posts/123", "edit_post_123", "edit_post", method: "patch") do
      '<input name="post[title]" type="text" id="post_title" value="Hello World" />'
    end

    assert_dom_equal expected, @rendered
  end

  def test_nested_fields_for_with_existing_records_on_a_supplied_nested_attributes_collection
    @post.comments = Array.new(2) { |id| Comment.new(id + 1) }

    form_for(@post) do |f|
      concat f.text_field(:title)
      concat f.fields_for(:comments, @post.comments) { |cf|
        concat cf.text_field(:name)
      }
    end

    expected = whole_form("/posts/123", "edit_post_123", "edit_post", method: "patch") do
      '<input name="post[title]" type="text" id="post_title" value="Hello World" />' \
      '<input id="post_comments_attributes_0_name" name="post[comments_attributes][0][name]" type="text" value="comment #1" />' \
      '<input id="post_comments_attributes_0_id" name="post[comments_attributes][0][id]" type="hidden" value="1" autocomplete="off" />' \
      '<input id="post_comments_attributes_1_name" name="post[comments_attributes][1][name]" type="text" value="comment #2" />' \
      '<input id="post_comments_attributes_1_id" name="post[comments_attributes][1][id]" type="hidden" value="2" autocomplete="off" />'
    end

    assert_dom_equal expected, @rendered
  end

  def test_nested_fields_for_arel_like
    @post.comments = ArelLike.new

    form_for(@post) do |f|
      concat f.text_field(:title)
      concat f.fields_for(:comments, @post.comments) { |cf|
        concat cf.text_field(:name)
      }
    end

    expected = whole_form("/posts/123", "edit_post_123", "edit_post", method: "patch") do
      '<input name="post[title]" type="text" id="post_title" value="Hello World" />' \
      '<input id="post_comments_attributes_0_name" name="post[comments_attributes][0][name]" type="text" value="comment #1" />' \
      '<input id="post_comments_attributes_0_id" name="post[comments_attributes][0][id]" type="hidden" value="1" autocomplete="off" />' \
      '<input id="post_comments_attributes_1_name" name="post[comments_attributes][1][name]" type="text" value="comment #2" />' \
      '<input id="post_comments_attributes_1_id" name="post[comments_attributes][1][id]" type="hidden" value="2" autocomplete="off" />'
    end

    assert_dom_equal expected, @rendered
  end

  def test_nested_fields_label_translation_with_more_than_10_records
    @post.comments = Array.new(11) { |id| Comment.new(id + 1) }

    mock = Minitest::Mock.new
    @post.comments.each do
      expect_called_with(mock, ["post.comments.body"], default: [:"comment.body", ""], scope: "helpers.label", returns: "body")
    end

    I18n.stub(:t, mock) do
      form_for(@post) do |f|
        f.fields_for(:comments) do |cf|
          concat cf.label(:body)
        end
      end
    end

    assert_mock(mock)
  end

  def test_nested_fields_for_with_existing_records_on_a_supplied_nested_attributes_collection_different_from_record_one
    comments = Array.new(2) { |id| Comment.new(id + 1) }
    @post.comments = []

    form_for(@post) do |f|
      concat f.text_field(:title)
      concat f.fields_for(:comments, comments) { |cf|
        concat cf.text_field(:name)
      }
    end

    expected = whole_form("/posts/123", "edit_post_123", "edit_post", method: "patch") do
      '<input name="post[title]" type="text" id="post_title" value="Hello World" />' \
      '<input id="post_comments_attributes_0_name" name="post[comments_attributes][0][name]" type="text" value="comment #1" />' \
      '<input id="post_comments_attributes_0_id" name="post[comments_attributes][0][id]" type="hidden" value="1" autocomplete="off" />' \
      '<input id="post_comments_attributes_1_name" name="post[comments_attributes][1][name]" type="text" value="comment #2" />' \
      '<input id="post_comments_attributes_1_id" name="post[comments_attributes][1][id]" type="hidden" value="2" autocomplete="off" />'
    end

    assert_dom_equal expected, @rendered
  end

  def test_nested_fields_for_on_a_nested_attributes_collection_association_yields_only_builder
    @post.comments = [Comment.new(321), Comment.new]
    yielded_comments = []

    form_for(@post) do |f|
      concat f.text_field(:title)
      concat f.fields_for(:comments) { |cf|
        concat cf.text_field(:name)
        yielded_comments << cf.object
      }
    end

    expected = whole_form("/posts/123", "edit_post_123", "edit_post", method: "patch") do
      '<input name="post[title]" type="text" id="post_title" value="Hello World" />' \
      '<input id="post_comments_attributes_0_name" name="post[comments_attributes][0][name]" type="text" value="comment #321" />' \
      '<input id="post_comments_attributes_0_id" name="post[comments_attributes][0][id]" type="hidden" value="321" autocomplete="off" />' \
      '<input id="post_comments_attributes_1_name" name="post[comments_attributes][1][name]" type="text" value="new comment" />'
    end

    assert_dom_equal expected, @rendered
    assert_equal yielded_comments, @post.comments
  end

  def test_nested_fields_for_with_child_index_option_override_on_a_nested_attributes_collection_association
    @post.comments = []

    form_for(@post) do |f|
      concat f.fields_for(:comments, Comment.new(321), child_index: "abc") { |cf|
        concat cf.text_field(:name)
      }
    end

    expected = whole_form("/posts/123", "edit_post_123", "edit_post", method: "patch") do
      '<input id="post_comments_attributes_abc_name" name="post[comments_attributes][abc][name]" type="text" value="comment #321" />' \
      '<input id="post_comments_attributes_abc_id" name="post[comments_attributes][abc][id]" type="hidden" value="321" autocomplete="off" />'
    end

    assert_dom_equal expected, @rendered
  end

  def test_nested_fields_for_with_child_index_as_lambda_option_override_on_a_nested_attributes_collection_association
    @post.comments = []

    form_for(@post) do |f|
      concat f.fields_for(:comments, Comment.new(321), child_index: -> { "abc" }) { |cf|
        concat cf.text_field(:name)
      }
    end

    expected = whole_form("/posts/123", "edit_post_123", "edit_post", method: "patch") do
      '<input id="post_comments_attributes_abc_name" name="post[comments_attributes][abc][name]" type="text" value="comment #321" />' \
      '<input id="post_comments_attributes_abc_id" name="post[comments_attributes][abc][id]" type="hidden" value="321" autocomplete="off" />'
    end

    assert_dom_equal expected, @rendered
  end

  class FakeAssociationProxy
    def to_ary
      [1, 2, 3]
    end
  end

  def test_nested_fields_for_with_child_index_option_override_on_a_nested_attributes_collection_association_with_proxy
    @post.comments = FakeAssociationProxy.new

    form_for(@post) do |f|
      concat f.fields_for(:comments, Comment.new(321), child_index: "abc") { |cf|
        concat cf.text_field(:name)
      }
    end

    expected = whole_form("/posts/123", "edit_post_123", "edit_post", method: "patch") do
      '<input id="post_comments_attributes_abc_name" name="post[comments_attributes][abc][name]" type="text" value="comment #321" />' \
      '<input id="post_comments_attributes_abc_id" name="post[comments_attributes][abc][id]" type="hidden" value="321" autocomplete="off" />'
    end

    assert_dom_equal expected, @rendered
  end

  def test_nested_fields_for_index_method_with_existing_records_on_a_nested_attributes_collection_association
    @post.comments = Array.new(2) { |id| Comment.new(id + 1) }

    form_for(@post) do |f|
      expected = 0
      @post.comments.each do |comment|
        f.fields_for(:comments, comment) { |cf|
          assert_equal expected, cf.index
          expected += 1
        }
      end
    end
  end

  def test_nested_fields_for_index_method_with_existing_and_new_records_on_a_nested_attributes_collection_association
    @post.comments = [Comment.new(321), Comment.new]

    form_for(@post) do |f|
      expected = 0
      @post.comments.each do |comment|
        f.fields_for(:comments, comment) { |cf|
          assert_equal expected, cf.index
          expected += 1
        }
      end
    end
  end

  def test_nested_fields_for_index_method_with_existing_records_on_a_supplied_nested_attributes_collection
    @post.comments = Array.new(2) { |id| Comment.new(id + 1) }

    form_for(@post) do |f|
      expected = 0
      f.fields_for(:comments, @post.comments) { |cf|
        assert_equal expected, cf.index
        expected += 1
      }
    end
  end

  def test_nested_fields_for_index_method_with_child_index_option_override_on_a_nested_attributes_collection_association
    @post.comments = []

    form_for(@post) do |f|
      f.fields_for(:comments, Comment.new(321), child_index: "abc") { |cf|
        assert_equal "abc", cf.index
      }
    end
  end

  def test_nested_fields_uses_unique_indices_for_different_collection_associations
    @post.comments = [Comment.new(321)]
    @post.tags = [Tag.new(123), Tag.new(456)]
    @post.comments[0].relevances = []
    @post.tags[0].relevances = []
    @post.tags[1].relevances = []

    form_for(@post) do |f|
      concat f.fields_for(:comments, @post.comments[0]) { |cf|
        concat cf.text_field(:name)
        concat cf.fields_for(:relevances, CommentRelevance.new(314)) { |crf|
          concat crf.text_field(:value)
        }
      }
      concat f.fields_for(:tags, @post.tags[0]) { |tf|
        concat tf.text_field(:value)
        concat tf.fields_for(:relevances, TagRelevance.new(3141)) { |trf|
          concat trf.text_field(:value)
        }
      }
      concat f.fields_for("tags", @post.tags[1]) { |tf|
        concat tf.text_field(:value)
        concat tf.fields_for(:relevances, TagRelevance.new(31415)) { |trf|
          concat trf.text_field(:value)
        }
      }
    end

    expected = whole_form("/posts/123", "edit_post_123", "edit_post", method: "patch") do
      '<input id="post_comments_attributes_0_name" name="post[comments_attributes][0][name]" type="text" value="comment #321" />' \
      '<input id="post_comments_attributes_0_relevances_attributes_0_value" name="post[comments_attributes][0][relevances_attributes][0][value]" type="text" value="commentrelevance #314" />' \
      '<input id="post_comments_attributes_0_relevances_attributes_0_id" name="post[comments_attributes][0][relevances_attributes][0][id]" type="hidden" value="314" autocomplete="off" />' \
      '<input id="post_comments_attributes_0_id" name="post[comments_attributes][0][id]" type="hidden" value="321" autocomplete="off" />' \
      '<input id="post_tags_attributes_0_value" name="post[tags_attributes][0][value]" type="text" value="tag #123" />' \
      '<input id="post_tags_attributes_0_relevances_attributes_0_value" name="post[tags_attributes][0][relevances_attributes][0][value]" type="text" value="tagrelevance #3141" />' \
      '<input id="post_tags_attributes_0_relevances_attributes_0_id" name="post[tags_attributes][0][relevances_attributes][0][id]" type="hidden" value="3141" autocomplete="off" />' \
      '<input id="post_tags_attributes_0_id" name="post[tags_attributes][0][id]" type="hidden" value="123" autocomplete="off" />' \
      '<input id="post_tags_attributes_1_value" name="post[tags_attributes][1][value]" type="text" value="tag #456" />' \
      '<input id="post_tags_attributes_1_relevances_attributes_0_value" name="post[tags_attributes][1][relevances_attributes][0][value]" type="text" value="tagrelevance #31415" />' \
      '<input id="post_tags_attributes_1_relevances_attributes_0_id" name="post[tags_attributes][1][relevances_attributes][0][id]" type="hidden" value="31415" autocomplete="off" />' \
      '<input id="post_tags_attributes_1_id" name="post[tags_attributes][1][id]" type="hidden" value="456" autocomplete="off" />'
    end

    assert_dom_equal expected, @rendered
  end

  def test_nested_fields_for_with_hash_like_model
    @author = HashBackedAuthor.new

    form_for(@post) do |f|
      concat f.fields_for(:author, @author) { |af|
        concat af.text_field(:name)
      }
    end

    expected = whole_form("/posts/123", "edit_post_123", "edit_post", method: "patch") do
      '<input id="post_author_attributes_name" name="post[author_attributes][name]" type="text" value="hash backed author" />'
    end

    assert_dom_equal expected, @rendered
  end

  def test_nested_fields_for_with_hash_with_indifferent_access_like_model_and_options
    @author = HashWithIndifferentAccessBackedAuthor.new

    form_for(@post) do |f|
      concat f.fields_for(:author, @author, {}) { |af|
        concat af.text_field(:name)
      }
    end

    expected = whole_form("/posts/123", "edit_post_123", "edit_post", method: "patch") do
      '<input id="post_author_attributes_name" name="post[author_attributes][name]" type="text" value="hash backed author" />'
    end

    assert_dom_equal expected, @rendered
  end

  def test_nested_fields_for_with_hash_with_indifferent_access_like_model_without_options
    @author = HashWithIndifferentAccessBackedAuthor.new

    form_for(@post) do |f|
      concat f.fields_for(:author, @author) { |af|
        concat af.text_field(:name)
      }
    end

    expected = whole_form("/posts/123", "edit_post_123", "edit_post", method: "patch")

    assert_dom_equal expected, @rendered
  end

  def test_fields_for
    @rendered = fields_for(:post, @post) do |f|
      concat f.text_field(:title)
      concat f.textarea(:body)
      concat f.checkbox(:secret)
    end

    expected =
      "<input name='post[title]' type='text' id='post_title' value='Hello World' />" \
      "<textarea name='post[body]' id='post_body'>\nBack to the hill and over it again!</textarea>" \
      "<input name='post[secret]' type='hidden' value='0' autocomplete='off' />" \
      "<input name='post[secret]' checked='checked' type='checkbox' id='post_secret' value='1' />"

    assert_dom_equal expected, @rendered
  end

  def test_fields_for_field_id
    fields_for(:post, @post) do |fields|
      assert_equal "post_title", fields.field_id(:title)
    end
  end

  def test_fields_for_with_index
    @rendered = fields_for("post[]", @post) do |f|
      concat f.text_field(:title)
      concat f.textarea(:body)
      concat f.checkbox(:secret)
    end

    expected =
      "<input name='post[123][title]' type='text' id='post_123_title' value='Hello World' />" \
      "<textarea name='post[123][body]' id='post_123_body'>\nBack to the hill and over it again!</textarea>" \
      "<input name='post[123][secret]' type='hidden' value='0' autocomplete='off' />" \
      "<input name='post[123][secret]' checked='checked' type='checkbox' id='post_123_secret' value='1' />"

    assert_dom_equal expected, @rendered
  end

  def test_fields_for_field_id_with_index_option
    fields_for(:post, @post) do |fields|
      assert_equal "post_5_title", fields.field_id(:title, index: 5)
    end
  end

  def test_fields_for_with_nil_index_option_override
    @rendered = fields_for("post[]", @post, index: nil) do |f|
      concat f.text_field(:title)
      concat f.textarea(:body)
      concat f.checkbox(:secret)
    end

    expected =
      "<input name='post[][title]' type='text' id='post__title' value='Hello World' />" \
      "<textarea name='post[][body]' id='post__body'>\nBack to the hill and over it again!</textarea>" \
      "<input name='post[][secret]' type='hidden' value='0' autocomplete='off' />" \
      "<input name='post[][secret]' checked='checked' type='checkbox' id='post__secret' value='1' />"

    assert_dom_equal expected, @rendered
  end

  def test_fields_for_with_index_option_override_field_id
    fields_for(:post, @post, index: 1) do |fields|
      assert_equal "post_1_title", fields.field_id(:title)
    end
  end

  def test_fields_for_with_index_option_override
    @rendered = fields_for("post[]", @post, index: "abc") do |f|
      concat f.text_field(:title)
      concat f.textarea(:body)
      concat f.checkbox(:secret)
    end

    expected =
      "<input name='post[abc][title]' type='text' id='post_abc_title' value='Hello World' />" \
      "<textarea name='post[abc][body]' id='post_abc_body'>\nBack to the hill and over it again!</textarea>" \
      "<input name='post[abc][secret]' type='hidden' value='0' autocomplete='off' />" \
      "<input name='post[abc][secret]' checked='checked' type='checkbox' id='post_abc_secret' value='1' />"

    assert_dom_equal expected, @rendered
  end

  def test_fields_for_without_object
    @rendered = fields_for(:post) do |f|
      concat f.text_field(:title)
      concat f.textarea(:body)
      concat f.checkbox(:secret)
    end

    expected =
      "<input name='post[title]' type='text' id='post_title' value='Hello World' />" \
      "<textarea name='post[body]' id='post_body'>\nBack to the hill and over it again!</textarea>" \
      "<input name='post[secret]' type='hidden' value='0' autocomplete='off' />" \
      "<input name='post[secret]' checked='checked' type='checkbox' id='post_secret' value='1' />"

    assert_dom_equal expected, @rendered
  end

  def test_fields_for_with_only_object
    @rendered = fields_for(@post) do |f|
      concat f.text_field(:title)
      concat f.textarea(:body)
      concat f.checkbox(:secret)
    end

    expected =
      "<input name='post[title]' type='text' id='post_title' value='Hello World' />" \
      "<textarea name='post[body]' id='post_body'>\nBack to the hill and over it again!</textarea>" \
      "<input name='post[secret]' type='hidden' value='0' autocomplete='off' />" \
      "<input name='post[secret]' checked='checked' type='checkbox' id='post_secret' value='1' />"

    assert_dom_equal expected, @rendered
  end

  def test_fields_for_object_with_bracketed_name
    @rendered = fields_for("author[post]", @post) do |f|
      concat f.label(:title)
      concat f.text_field(:title)
    end

    assert_dom_equal "<label for=\"author_post_title\">Title</label>" \
    "<input name='author[post][title]' type='text' id='author_post_title' value='Hello World' />",
      @rendered
  end

  def test_fields_for_object_with_bracketed_name_and_index
    @rendered = fields_for("author[post]", @post, index: 1) do |f|
      concat f.label(:title)
      concat f.text_field(:title)
    end

    assert_dom_equal "<label for=\"author_post_1_title\">Title</label>" \
      "<input name='author[post][1][title]' type='text' id='author_post_1_title' value='Hello World' />",
      @rendered
  end

  def test_form_builder_does_not_have_form_for_method
    assert_not_includes ActionView::Helpers::FormBuilder.instance_methods, :form_for
  end

  def test_form_builder_has_all_field_helpers
    builder = ActionView::Helpers::FormBuilder.new(:post, @post, self, {})
    field_helpers = ActionView::Helpers::FormBuilder.field_helpers

    (field_helpers - [:label, :checkbox, :radio_button, :fields_for, :fields, :hidden_field, :file_field]).each do |field_helper|
      assert_respond_to builder, field_helper
    end
  end

  def test_form_for_and_fields_for
    form_for(@post, as: :post, html: { id: "create-post" }) do |post_form|
      concat post_form.text_field(:title)
      concat post_form.textarea(:body)

      concat fields_for(:parent_post, @post) { |parent_fields|
        concat parent_fields.checkbox(:secret)
      }
    end

    expected = whole_form("/posts/123", "create-post", "edit_post", method: "patch") do
      "<input name='post[title]' type='text' id='post_title' value='Hello World' />" \
      "<textarea name='post[body]' id='post_body'>\nBack to the hill and over it again!</textarea>" \
      "<input name='parent_post[secret]' type='hidden' value='0' autocomplete='off' />" \
      "<input name='parent_post[secret]' checked='checked' type='checkbox' id='parent_post_secret' value='1' />"
    end

    assert_dom_equal expected, @rendered
  end

  def test_form_for_and_fields_for_with_object
    form_for(@post, as: :post, html: { id: "create-post" }) do |post_form|
      concat post_form.text_field(:title)
      concat post_form.textarea(:body)

      concat post_form.fields_for(@comment) { |comment_fields|
        concat comment_fields.text_field(:name)
      }
    end

    expected = whole_form("/posts/123", "create-post", "edit_post", method: "patch") do
      "<input name='post[title]' type='text' id='post_title' value='Hello World' />" \
      "<textarea name='post[body]' id='post_body'>\nBack to the hill and over it again!</textarea>" \
      "<input name='post[comment][name]' type='text' id='post_comment_name' value='new comment' />"
    end

    assert_dom_equal expected, @rendered
  end

  def test_form_for_and_fields_for_with_non_nested_association_and_without_object
    form_for(@post) do |f|
      concat f.fields_for(:category) { |c|
        concat c.text_field(:name)
      }
    end

    expected = whole_form("/posts/123", "edit_post_123", "edit_post", method: "patch") do
      "<input name='post[category][name]' type='text' id='post_category_name' />"
    end

    assert_dom_equal expected, @rendered
  end

  class LabelledFormBuilder < ActionView::Helpers::FormBuilder
    (field_helpers - %w(hidden_field)).each do |selector|
      class_eval <<-RUBY_EVAL, __FILE__, __LINE__ + 1
        def #{selector}(field, *args, &proc)
          ("<label for='\#{field}'>\#{field.to_s.humanize}:</label> " + super + "<br/>").html_safe
        end
      RUBY_EVAL
    end
  end

  def test_form_for_with_labelled_builder
    form_for(@post, builder: LabelledFormBuilder) do |f|
      concat f.text_field(:title)
      concat f.textarea(:body)
      concat f.checkbox(:secret)
    end

    expected = whole_form("/posts/123", "edit_post_123", "edit_post", method: "patch") do
      "<label for='title'>Title:</label> <input name='post[title]' type='text' id='post_title' value='Hello World' /><br/>" \
      "<label for='body'>Body:</label> <textarea name='post[body]' id='post_body'>\nBack to the hill and over it again!</textarea><br/>" \
      "<label for='secret'>Secret:</label> <input name='post[secret]' type='hidden' value='0' autocomplete='off' /><input name='post[secret]' checked='checked' type='checkbox' id='post_secret' value='1' /><br/>"
    end

    assert_dom_equal expected, @rendered
  end

  def test_default_form_builder
    old_default_form_builder, ActionView::Base.default_form_builder =
      ActionView::Base.default_form_builder, LabelledFormBuilder

    form_for(@post) do |f|
      concat f.text_field(:title)
      concat f.textarea(:body)
      concat f.checkbox(:secret)
    end

    expected = whole_form("/posts/123", "edit_post_123", "edit_post", method: "patch") do
      "<label for='title'>Title:</label> <input name='post[title]' type='text' id='post_title' value='Hello World' /><br/>" \
      "<label for='body'>Body:</label> <textarea name='post[body]' id='post_body'>\nBack to the hill and over it again!</textarea><br/>" \
      "<label for='secret'>Secret:</label> <input name='post[secret]' type='hidden' value='0' autocomplete='off' /><input name='post[secret]' checked='checked' type='checkbox' id='post_secret' value='1' /><br/>"
    end

    assert_dom_equal expected, @rendered
  ensure
    ActionView::Base.default_form_builder = old_default_form_builder
  end

  def test_lazy_loading_default_form_builder
    old_default_form_builder, ActionView::Base.default_form_builder =
      ActionView::Base.default_form_builder, "FormHelperTest::LabelledFormBuilder"

    form_for(@post) do |f|
      concat f.text_field(:title)
    end

    expected = whole_form("/posts/123", "edit_post_123", "edit_post", method: "patch") do
      "<label for='title'>Title:</label> <input name='post[title]' type='text' id='post_title' value='Hello World' /><br/>"
    end

    assert_dom_equal expected, @rendered
  ensure
    ActionView::Base.default_form_builder = old_default_form_builder
  end

  def test_form_builder_override
    self.default_form_builder = LabelledFormBuilder

    @rendered = fields_for(:post, @post) do |f|
      concat f.text_field(:title)
    end

    expected = "<label for='title'>Title:</label> <input name='post[title]' type='text' id='post_title' value='Hello World' /><br/>"

    assert_dom_equal expected, @rendered
  end

  def test_lazy_loading_form_builder_override
    self.default_form_builder = "FormHelperTest::LabelledFormBuilder"

    @rendered = fields_for(:post, @post) do |f|
      concat f.text_field(:title)
    end

    expected = "<label for='title'>Title:</label> <input name='post[title]' type='text' id='post_title' value='Hello World' /><br/>"

    assert_dom_equal expected, @rendered
  end

  def test_fields_for_with_labelled_builder
    @rendered = fields_for(:post, @post, builder: LabelledFormBuilder) do |f|
      concat f.text_field(:title)
      concat f.textarea(:body)
      concat f.checkbox(:secret)
    end

    expected =
      "<label for='title'>Title:</label> <input name='post[title]' type='text' id='post_title' value='Hello World' /><br/>" \
      "<label for='body'>Body:</label> <textarea name='post[body]' id='post_body'>\nBack to the hill and over it again!</textarea><br/>" \
      "<label for='secret'>Secret:</label> <input name='post[secret]' type='hidden' value='0' autocomplete='off' /><input name='post[secret]' checked='checked' type='checkbox' id='post_secret' value='1' /><br/>"

    assert_dom_equal expected, @rendered
  end

  def test_form_for_with_labelled_builder_with_nested_fields_for_without_options_hash
    klass = nil

    form_for(@post, builder: LabelledFormBuilder) do |f|
      f.fields_for(:comments, Comment.new) do |nested_fields|
        klass = nested_fields.class
        ""
      end
    end

    assert_equal LabelledFormBuilder, klass
  end

  def test_form_for_with_labelled_builder_with_nested_fields_for_with_options_hash
    klass = nil

    form_for(@post, builder: LabelledFormBuilder) do |f|
      f.fields_for(:comments, Comment.new, index: "foo") do |nested_fields|
        klass = nested_fields.class
        ""
      end
    end

    assert_equal LabelledFormBuilder, klass
  end

  def test_form_for_with_labelled_builder_path
    path = nil

    form_for(@post, builder: LabelledFormBuilder) do |f|
      path = f.to_partial_path
      ""
    end

    assert_equal "labelled_form", path
  end

  class LabelledFormBuilderSubclass < LabelledFormBuilder; end

  def test_to_partial_path_for_subclass_without_builder_suffix
    path = nil

    form_for(@post, builder: LabelledFormBuilderSubclass) do |f|
      path = f.to_partial_path
      ""
    end

    assert_equal "labelled_form_builder_subclass", path
  end

  def test_form_for_with_labelled_builder_with_nested_fields_for_with_custom_builder
    klass = nil

    form_for(@post, builder: LabelledFormBuilder) do |f|
      f.fields_for(:comments, Comment.new, builder: LabelledFormBuilderSubclass) do |nested_fields|
        klass = nested_fields.class
        ""
      end
    end

    assert_equal LabelledFormBuilderSubclass, klass
  end

  def test_form_for_with_html_options_adds_options_to_form_tag
    form_for(@post, html: { id: "some_form", class: "some_class", multipart: true }) do |f| end
    expected = whole_form("/posts/123", "some_form", "some_class", method: "patch", multipart: "multipart/form-data")

    assert_dom_equal expected, @rendered
  end

  def test_form_for_with_string_url_option
    form_for(@post, url: "http://www.otherdomain.com") do |f| end

    assert_dom_equal whole_form("http://www.otherdomain.com", "edit_post_123", "edit_post", method: "patch"), @rendered
  end

  def test_form_for_with_hash_url_option
    form_for(@post, url: { controller: "controller", action: "action" }) do |f| end

    assert_equal "controller", @url_for_options[:controller]
    assert_equal "action", @url_for_options[:action]
  end

  def test_form_for_with_record_url_option
    form_for(@post, url: @post) do |f| end

    expected = whole_form("/posts/123", "edit_post_123", "edit_post", method: "patch")
    assert_dom_equal expected, @rendered
  end

  def test_form_for_with_existing_object
    form_for(@post) do |f| end

    expected = whole_form("/posts/123", "edit_post_123", "edit_post", method: "patch")
    assert_dom_equal expected, @rendered
  end

  def test_form_for_with_new_object
    post = Post.new
    post.persisted = false
    def post.to_key; nil; end

    form_for(post) do |f| end

    expected = whole_form("/posts", "new_post", "new_post")
    assert_dom_equal expected, @rendered
  end

  def test_form_for_with_existing_object_in_list
    @comment.save
    form_for([@post, @comment]) { }

    expected = whole_form(post_comment_path(@post, @comment), "edit_comment_1", "edit_comment", method: "patch")
    assert_dom_equal expected, @rendered
  end

  def test_form_for_with_new_object_in_list
    form_for([@post, @comment]) { }

    expected = whole_form(post_comments_path(@post), "new_comment", "new_comment")
    assert_dom_equal expected, @rendered
  end

  def test_form_for_with_existing_object_and_namespace_in_list
    @comment.save
    form_for([:admin, @post, @comment]) { }

    expected = whole_form(admin_post_comment_path(@post, @comment), "edit_comment_1", "edit_comment", method: "patch")
    assert_dom_equal expected, @rendered
  end

  def test_form_for_with_new_object_and_namespace_in_list
    form_for([:admin, @post, @comment]) { }

    expected = whole_form(admin_post_comments_path(@post), "new_comment", "new_comment")
    assert_dom_equal expected, @rendered
  end

  def test_form_for_with_existing_object_and_custom_url
    form_for(@post, url: "/super_posts") do |f| end

    expected = whole_form("/super_posts", "edit_post_123", "edit_post", method: "patch")
    assert_dom_equal expected, @rendered
  end

  def test_form_for_with_default_method_as_patch
    form_for(@post) { }
    expected = whole_form("/posts/123", "edit_post_123", "edit_post", method: "patch")
    assert_dom_equal expected, @rendered
  end

  def test_form_for_with_data_attributes
    form_for(@post, data: { behavior: "stuff" }, remote: true) { }
    assert_match %r|data-behavior="stuff"|, @rendered
    assert_match %r|data-remote="true"|, @rendered
  end

  def test_form_for_nested_html_attributes
    form_for(@post, html: { hx: { post: "/path", data: { open: false } } }) { }

    assert_dom "form[hx-post=?][hx-data=?]", "/path", { open: false }.to_json
  end

  def test_fields_for_returns_block_result
    output = fields_for(Post.new) { |f| "fields" }
    assert_equal "fields", output
  end

  def test_form_for_only_instantiates_builder_once
    initialization_count = 0
    builder_class = Class.new(ActionView::Helpers::FormBuilder) do
      define_method :initialize do |*args|
        super(*args)
        initialization_count += 1
      end
    end

    form_for(@post, builder: builder_class) { }
    assert_equal 1, initialization_count, "form builder instantiated more than once"
  end

  def test_form_for_with_new_cpk_model
    form_for(Cpk::Book.new) { }

    expected = whole_form("/cpk/books", "new_cpk_book", "new_cpk_book", method: "post")
    assert_dom_equal expected, @rendered
  end

  def test_form_for_with_persisted_cpk_model
    form_for(Cpk::Book.new(id: [1, 2], title: "Some book")) { }

    expected = whole_form("/cpk/books/1-2", "edit_cpk_book_1_2", "edit_cpk_book", method: "patch")
    assert_dom_equal expected, @rendered
  end

  class FormHelperRactorTest < ActiveSupport::TestCase
    include ActiveSupport::Testing::Isolation
    include ActiveSupport::Testing::RactorsAssertions

    test "the settings are readable from a non-main Ractor" do
      expected = [
        ActionView::Helpers::FormHelper.form_with_generates_remote_forms,
        ActionView::Helpers::FormHelper.form_with_generates_ids,
        ActionView::Helpers::FormHelper.multiple_file_field_include_hidden,
      ]

      assert_equal expected, on_ractor {
        helper = ActionView::Helpers::FormHelper
        [
          helper.form_with_generates_remote_forms,
          helper.form_with_generates_ids,
          helper.multiple_file_field_include_hidden,
        ]
      }
    end
  end

  private
    def hidden_fields(options = {})
      method = options[:method]

      if options.fetch(:enforce_utf8, true)
        txt = +%{<input name="utf8" type="hidden" value="&#x2713;" autocomplete="off" />}
      else
        txt = +""
      end

      if method && !%w(get post).include?(method.to_s)
        txt << %{<input name="_method" type="hidden" value="#{method}" autocomplete="off" />}
      end

      txt
    end

    def form_text(action = "/", id = nil, html_class = nil, remote = nil, multipart = nil, method = nil)
      txt =  +%{<form accept-charset="UTF-8"} + (action ? %{ action="#{action}"} : "")
      txt << %{ enctype="multipart/form-data"} if multipart
      txt << %{ data-remote="true"} if remote
      txt << %{ class="#{html_class}"} if html_class
      txt << %{ id="#{id}"} if id
      method = method.to_s == "get" ? "get" : "post"
      txt << %{ method="#{method}">}
    end

    def whole_form(action = "/", id = nil, html_class = nil, options = {})
      contents = block_given? ? yield : ""

      method, remote, multipart = options.values_at(:method, :remote, :multipart)

      form_text(action, id, html_class, remote, multipart, method) + hidden_fields(options.slice :method, :enforce_utf8) + contents + "</form>"
    end

    def protect_against_forgery?
      false
    end

    def with_default_enforce_utf8(value)
      old_value = ActionView::Helpers::FormTagHelper.default_enforce_utf8
      ActionView::Helpers::FormTagHelper.default_enforce_utf8 = value

      yield
    ensure
      ActionView::Helpers::FormTagHelper.default_enforce_utf8 = old_value
    end
end
