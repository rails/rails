# frozen_string_literal: true

require_relative "../abstract_unit"

class FakeParallelizationReporter
  attr_reader :results

  def initialize
    @results = []
  end

  def synchronize
    yield
  end

  def prerecord(_klass, _name)
  end

  def record(result)
    @results << result
  end
end

class ServerTest < ActiveSupport::TestCase
  test "server tracks active workers" do
    distributor = ActiveSupport::Testing::Parallelization::SharedQueueDistributor.new
    server = ActiveSupport::Testing::Parallelization::Server.new(distributor: distributor)

    assert_false server.active_workers?

    server.start_worker("worker-1", 1234)
    assert_true server.active_workers?

    server.stop_worker("worker-1")
    assert_false server.active_workers?
  end

  test "server removes dead workers" do
    distributor = ActiveSupport::Testing::Parallelization::SharedQueueDistributor.new
    server = ActiveSupport::Testing::Parallelization::Server.new(distributor: distributor)

    server.start_worker("worker-1", 1234)
    server.start_worker("worker-2", 5678)
    assert_true server.active_workers?

    server.remove_dead_workers([1234])
    assert server.active_workers?  # worker-2 still active

    server.remove_dead_workers([5678])
    assert_not server.active_workers?  # all workers gone
  end

  test "server removes a worker registered after it stopped once its process is gone" do
    skip "Process-based parallelization requires fork" unless Process.respond_to?(:fork)

    distributor = ActiveSupport::Testing::Parallelization::SharedQueueDistributor.new
    server = ActiveSupport::Testing::Parallelization::Server.new(distributor: distributor)
    pid = fork { exit!(0) }

    # The parent may register a worker it forked after the worker stopped.
    server.start_worker("worker-1", pid)
    server.stop_worker("worker-1")
    server.start_worker("worker-1", pid)
    assert_true server.active_workers?

    Timeout.timeout(5, Minitest::Assertion, "Expected shutdown to not hang") { server.shutdown }
    assert_false server.active_workers?
    assert_predicate server.worker_exit_status(pid), :success?
  end

  test "record_worker_errors records worker errors as failed results" do
    distributor = ActiveSupport::Testing::Parallelization::SharedQueueDistributor.new
    server = ActiveSupport::Testing::Parallelization::Server.new(distributor: distributor)
    reporter = FakeParallelizationReporter.new

    result = Minitest::Result.new("test_passes")
    result.klass = "SomeTest"
    server.record(reporter, result)

    error = RuntimeError.new("cleanup failed in worker 0")
    error.set_backtrace(["test.rb:1:in 'block'"])
    server.report_worker_error(0, error)

    server.record_worker_errors

    assert_equal 2, reporter.results.size
    failure = reporter.results.last
    assert_equal "parallelize_teardown", failure.name
    assert_equal "Parallelization worker 0", failure.klass
    assert_equal 1, failure.failures.size
    assert_includes failure.failures.first.message, "cleanup failed in worker 0"
  end

  test "record_worker_errors gives each failed result a source location" do
    # Rails::TestUnitReporter builds its rerun snippet from it with
    # File.expand_path, which raises TypeError when it is nil.
    distributor = ActiveSupport::Testing::Parallelization::SharedQueueDistributor.new
    server = ActiveSupport::Testing::Parallelization::Server.new(distributor: distributor)
    reporter = FakeParallelizationReporter.new

    result = Minitest::Result.new("test_passes")
    result.klass = "SomeTest"
    server.record(reporter, result)
    server.report_worker_error(0, RuntimeError.new("cleanup failed in worker 0"))

    server.record_worker_errors

    file, line = reporter.results.last.source_location
    assert_kind_of String, file
    assert_kind_of Integer, line
  end

  test "record_worker_errors raises when no result was ever recorded" do
    distributor = ActiveSupport::Testing::Parallelization::SharedQueueDistributor.new
    server = ActiveSupport::Testing::Parallelization::Server.new(distributor: distributor)

    server.report_worker_error(1, RuntimeError.new("cleanup failed in worker 1"))

    error = assert_raises(RuntimeError) { server.record_worker_errors }
    assert_includes error.message, "parallelize_teardown failed"
    assert_includes error.message, "worker 1"
  end

  test "report_worker_error raises DRbConnError for an error the server cannot unmarshal" do
    distributor = ActiveSupport::Testing::Parallelization::SharedQueueDistributor.new
    server = ActiveSupport::Testing::Parallelization::Server.new(distributor: distributor)
    unknown = DRb::DRbUnknown.new(NameError.new("uninitialized constant WorkerOnlyError"), "")

    assert_raises(DRb::DRbConnError) { server.report_worker_error(0, unknown) }
    assert_nothing_raised { server.record_worker_errors }
  end
end
