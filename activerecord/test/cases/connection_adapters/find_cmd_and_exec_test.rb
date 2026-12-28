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

        assert_equal [client_path("second"), "--flag"], find_cmd_and_exec(%w[first second], "--flag")
      end

      def test_find_cmd_returns_the_path_of_the_first_command_on_the_path
        put_on_path("second")

        assert_equal client_path("second"), AbstractAdapter.find_cmd(%w[first second])
      end

      def test_find_cmd_respects_command_order_across_directories
        put_on_path("second")
        Dir.mktmpdir do |other_dir|
          first = File.join(other_dir, "first#{RbConfig::CONFIG["EXEEXT"]}")
          File.write(first, "")
          File.chmod(0755, first)
          ENV["PATH"] = [@stubbed_path, other_dir].join(File::PATH_SEPARATOR)

          assert_equal first, AbstractAdapter.find_cmd(%w[first second])
        end
      end

      def test_find_cmd_treats_empty_path_entries_as_the_current_directory
        put_on_path("first")

        Dir.chdir(@stubbed_path) do
          [["", "missing"], ["missing", "", "other"], ["missing", ""]].each do |entries|
            ENV["PATH"] = entries.join(File::PATH_SEPARATOR)

            assert_equal "./first#{RbConfig::CONFIG["EXEEXT"]}", AbstractAdapter.find_cmd("first")
          end
        end
      end

      def test_find_cmd_skips_a_file_that_is_not_executable
        File.write(client_path("first"), "")
        skip "The platform treats the file as executable" if File.executable?(client_path("first"))

        assert_nil AbstractAdapter.find_cmd(%w[first])
      end

      def test_takes_the_arguments_from_a_block_called_with_the_command_found
        put_on_path("second")

        executed = find_cmd_and_exec(%w[first second]) { |command| ["--for=#{command}"] }

        assert_equal [client_path("second"), "--for=#{client_path("second")}"], executed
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
