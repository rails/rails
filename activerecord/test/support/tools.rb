# frozen_string_literal: true

$: << File.expand_path("test", COMPONENT_ROOT)

require "bundler/setup"

require "rails/test_unit/runner"
require "rails/test_unit/reporter"
require "rails/test_unit/line_filtering"
require "active_support"
require "active_support/test_case"

require "rake/testtask"

Rails::TestUnit::Runner.singleton_class.prepend Module.new {
  private
    def list_tests(patterns)
      tests = super
      if patterns.empty?
        tests.concat FileList["test/cases/adapters/#{adapter_name}/**/*_test.rb"]
        case adapter_name
        when "mysql2", "trilogy"
          tests.concat(FileList["test/cases/adapters/abstract_mysql_adapter/**/*_test.rb"])
        end
      end
      tests
    end

    def default_test_exclude_glob
      ENV["DEFAULT_TEST_EXCLUDE"] || "test/cases/adapters/*/*_test.rb"
    end

    def adapter_name
      # sqlite3_mem and sqlite3_ractor run the sqlite3 adapter tests, as in the Rakefile.
      (ENV["ARCONN"] || "sqlite3")[/\A[a-z0-9]+/]
    end
}

ActiveSupport::TestCase.extend Rails::LineFiltering
Rails::TestUnitReporter.app_root ||= COMPONENT_ROOT
Rails::TestUnitReporter.executable = "bin/test"

Rails::TestUnit::Runner.parse_options(ARGV)
Rails::TestUnit::Runner.run(ARGV)
