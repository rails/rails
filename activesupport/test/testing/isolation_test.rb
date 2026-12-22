# frozen_string_literal: true

require_relative "../abstract_unit"
require "active_support/testing/isolation"

class IsolationTest < ActiveSupport::TestCase
  def test_forking_env
    ENV.stub(:[], nil) do
      Process.stub(:respond_to?, true) do
        assert_true ActiveSupport::Testing::Isolation.forking_env?
      end

      Process.stub(:respond_to?, false) do
        assert_false ActiveSupport::Testing::Isolation.forking_env?
      end
    end

    ENV.stub(:[], "1") do
      assert_false ActiveSupport::Testing::Isolation.forking_env?
    end
  end
end
