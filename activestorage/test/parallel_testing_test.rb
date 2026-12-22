# frozen_string_literal: true

require "test_helper"
require "open3"
require "tmpdir"

class ActiveStorage::ParallelTestingTest < ActiveSupport::TestCase
  setup do
    skip "Process-based parallelization requires fork" unless Process.respond_to?(:fork)
  end

  test "forked workers can upload and read the same key independently" do
    Dir.mktmpdir do |root|
      run_parallel_tests(root, "lazy")

      files = Dir.glob("#{root}/local/worker-*/*/*/same-key").sort
      assert_equal ["worker 0", "worker 1"], files.map { |path| File.read(path) }
    end
  end

  test "workers keep the service instances selected before the fork" do
    Dir.mktmpdir { |root| run_parallel_tests(root, "preloaded") }
  end

  private
    def run_parallel_tests(root, mode)
      env = { "CI" => nil, "PARALLEL_WORKERS" => nil }
      script = File.expand_path("fixtures/parallel_disk_services.rb", __dir__)
      output, status = Open3.capture2e(env, RbConfig.ruby, script, root, mode)

      assert_predicate status, :success?, output
      assert_includes output, "Running 2 tests in parallel using 2 processes"
    end
end
