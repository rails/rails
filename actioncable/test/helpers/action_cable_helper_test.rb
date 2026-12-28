# frozen_string_literal: true

require "test_helper"
require "action_view/test_case"
require "active_support/core_ext/object/with"

class ActionCable::Helpers::ActionCableHelperTest < ActionView::TestCase
  tests ActionCable::Helpers::ActionCableHelper

  setup do
    @original_url = ActionCable.server.config.url
    @original_mount_path = ActionCable.server.config.mount_path
    ActionCable.server.config.url = nil
    ActionCable.server.config.mount_path = "/cable"
  end

  teardown do
    ActionCable.server.config.url = @original_url
    ActionCable.server.config.mount_path = @original_mount_path
  end

  test "mount path is used when relative_url_root is unset" do
    @controller.config.with(relative_url_root: nil) do
      assert_dom_equal(
        %(<meta name="action-cable-url" content="/cable" />),
        action_cable_meta_tag
      )
    end
  end

  test "mount path is prefixed with relative_url_root" do
    @controller.config.with(relative_url_root: "/subdir") do
      assert_dom_equal(
        %(<meta name="action-cable-url" content="/subdir/cable" />),
        action_cable_meta_tag
      )
    end
  end

  test "trailing slash on relative_url_root is not doubled" do
    @controller.config.with(relative_url_root: "/subdir/") do
      assert_dom_equal(
        %(<meta name="action-cable-url" content="/subdir/cable" />),
        action_cable_meta_tag
      )
    end
  end

  test "explicit action cable url is left unchanged" do
    ActionCable.server.config.with(url: "wss://example.com/cable") do
      @controller.config.with(relative_url_root: "/subdir") do
        assert_dom_equal(
          %(<meta name="action-cable-url" content="wss://example.com/cable" />),
          action_cable_meta_tag
        )
      end
    end
  end
end
