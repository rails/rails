# frozen_string_literal: true

require_relative "abstract_unit"

class ParallelizationTest < ActiveSupport::TestCase
  def setup
    @original_worker_id = ActiveSupport::TestCase.parallel_worker_id
  end

  def teardown
    ActiveSupport::TestCase.parallel_worker_id = @original_worker_id
  end

  test "parallel_worker_id is accessible as an attribute and method" do
    ActiveSupport::TestCase.parallel_worker_id = nil
    assert_nil ActiveSupport::TestCase.parallel_worker_id
    assert_nil parallel_worker_id
  end

  test "parallel_worker_id is set and accessible from class and instance" do
    ActiveSupport::TestCase.parallel_worker_id = 3

    assert_equal 3, ActiveSupport::TestCase.parallel_worker_id
    assert_equal 3, parallel_worker_id
  end

  test "parallel_worker_id persists across test subclasses" do
    ActiveSupport::TestCase.parallel_worker_id = 5

    subclass = Class.new(ActiveSupport::TestCase)
    assert_equal 5, subclass.parallel_worker_id

    instance = subclass.new("test")
    assert_equal 5, instance.parallel_worker_id
  end

  test "shutdown handles dead workers gracefully" do
    parallelization = ActiveSupport::Testing::Parallelization.new(1)
    parallelization.start

    sleep 0.25

    server = parallelization.instance_variable_get(:@queue_server)
    assert server.active_workers?

    worker_pids = parallelization.instance_variable_get(:@worker_pool)
    Process.kill("KILL", worker_pids.first)
    sleep 0.25

    Timeout.timeout(2.5, Minitest::Assertion, "Expected shutdown to not hang") { parallelization.shutdown }
    assert_not server.active_workers?
  end

  test "shutdown stops the DRb service started in initialize" do
    skip "Process-based parallelization requires fork" unless Process.respond_to?(:fork)

    parallelization = ActiveSupport::Testing::Parallelization.new(1)
    parallelization.start
    parallelization.shutdown

    leaked = Thread.list
      .reject { |t| t == Thread.main }
      .select(&:alive?)
      .select do |t|
        bt = Array(t.backtrace).join("\n")
        bt.include?("drb/drb.rb") && bt.match?(/accept_or_shutdown|main_loop/)
      end

    assert_empty leaked,
      "Expected Parallelization#shutdown to call DRb.stop_service. Leaked:\n" +
      leaked.map { |t| Array(t.backtrace).first(5).join("\n  ") }.join("\n---\n")
  end

  test "shutdown calls shutdown_hooks" do
    called = false
    ActiveSupport::Testing::Parallelization.shutdown_hook { called = true }

    parallelization = ActiveSupport::Testing::Parallelization.new(1)
    parallelization.start
    parallelization.shutdown

    assert called, "shutdown_hooks should be called during shutdown"
  ensure
    ActiveSupport::Testing::Parallelization.class_variable_get(:@@shutdown_hooks).pop
  end

  test "run_cleanup_hooks run once in each worker with the worker number" do
    reader, writer = IO.pipe
    ActiveSupport::Testing::Parallelization.run_cleanup_hook do |number|
      writer.puts "#{Process.pid}:#{number.inspect}"
    end

    parallelization = ActiveSupport::Testing::Parallelization.new(2)
    parallelization.start
    parallelization.shutdown
    writer.close

    calls = reader.read.lines(chomp: true).map { |line| line.split(":") }

    assert_equal ["0", "1"], calls.map(&:last).sort
    assert_not_includes calls.map(&:first), Process.pid.to_s, "run_cleanup_hooks should not run in the parent process"
  ensure
    reader&.close
    writer&.close
    ActiveSupport::Testing::Parallelization.class_variable_get(:@@run_cleanup_hooks).pop
  end
end
