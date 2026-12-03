# frozen_string_literal: true

require "cases/helper"
require "support/client_binaries_helper"

module ActiveRecord
  module ConnectionAdapters
    class FindCmdAndExecTest < ActiveRecord::TestCase
      include ClientBinariesHelper

      def setup
        stub_path
      end

      def teardown
        restore_path
      end

      def test_executes_the_first_command_on_the_path_with_the_given_arguments
        put_on_path("second")

        assert_equal [File.join(@stubbed_path, "second"), "--flag"], find_cmd_and_exec(%w[first second], "--flag")
      end

      def test_find_cmd_returns_the_path_of_the_first_command_on_the_path
        put_on_path("second")

        assert_equal File.join(@stubbed_path, "second"), AbstractAdapter.find_cmd(%w[first second])
      end

      def test_find_cmd_skips_a_file_that_is_not_executable
        File.write(File.join(@stubbed_path, "first"), "")

        assert_nil AbstractAdapter.find_cmd(%w[first])
      end

      private
        def find_cmd_and_exec(...)
          executed = nil
          AbstractAdapter.stub(:exec, ->(*args) { executed = args }) do
            AbstractAdapter.find_cmd_and_exec(...)
          end
          executed
        end
    end
  end
end
