# frozen_string_literal: true

require_relative "abstract_unit"

class ParallelizationCleanupTest < ActiveSupport::TestCase
  test "passes" do
    assert true
  end
end

class ParallelizationDeadWorkerTest < ActiveSupport::TestCase
  # Run only by the workers that ParallelizationTest starts.
  def self.runnable_methods
    []
  end

  test "dies" do
    Process.kill("KILL", Process.pid)
    sleep
  end

  test "stranded" do
    assert true
  end

  test "dies late" do
    Process.kill("KILL", Process.pid)
    sleep
  end

  test "exits" do
    exit
  end

  test "is terminated" do
    Process.kill("TERM", Process.pid)
    sleep
  end

  test "breaks the reporter" do
    assert true
  end
end

class ParallelizationWaitingTest < ActiveSupport::TestCase
  class_attribute :stopped_path

  # Run only by the workers that ParallelizationTest starts.
  def self.runnable_methods
    []
  end

  test "waits for the other worker" do
    Timeout.timeout(5, Minitest::Assertion, "Expected the other worker to stop") do
      sleep 0.01 until File.exist?(stopped_path)
    end
    assert true
  end
end

class ParallelizationBrokenReporter < Minitest::CompositeReporter
  def record(result)
    raise "reporter broke" if result.name == "test_breaks_the_reporter"
    super
  end
end

# Stands for what may happen to a worker between its fork and its
# start_worker call: a kill, or a slow start.
module ParallelizationWorkerStartHook
  attr_accessor :before_start

  private
    def set_process_title(status)
      before_start.call if status == "(starting)"
      super
    end
end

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
    # Use a blocking queue strategy so workers wait for work
    blocking_distributor = ActiveSupport::Testing::Parallelization::SharedQueueDistributor.new

    parallelization = ActiveSupport::Testing::Parallelization.new(1)
    server = parallelization.instance_variable_get(:@queue_server)

    # Replace distributor with one that blocks
    server.instance_variable_set(:@distributor, blocking_distributor)

    parallelization.start

    sleep 0.5

    assert_true server.active_workers?

    worker_pids = parallelization.instance_variable_get(:@worker_pool)
    Process.kill("KILL", worker_pids.first)
    sleep 0.25

    # No result was recorded, so the killed worker fails the run by raising.
    error = Timeout.timeout(2.5, Minitest::Assertion, "Expected shutdown to not hang") do
      assert_raises(RuntimeError) { parallelization.shutdown }
    end
    assert_includes error.message, "worker exited unexpectedly"
    assert_false server.active_workers?
  end

  test "shutdown handles workers that die during server shutdown" do
    # Regression test: workers that exit without calling stop_worker while
    # Server#shutdown waits for them must still be detected.
    parallelization = ActiveSupport::Testing::Parallelization.new(1)
    server = parallelization.instance_variable_get(:@queue_server)
    url = parallelization.instance_variable_get(:@url)

    # Use a shared queue distributor so the worker blocks waiting for work
    blocking_distributor = ActiveSupport::Testing::Parallelization::SharedQueueDistributor.new
    server.instance_variable_set(:@distributor, blocking_distributor)

    # Fork a worker that registers but will be killed mid-shutdown
    worker_pid = fork do
      DRb.stop_service
      queue = DRbObject.new_with_uri(url)
      queue.start_worker(0, Process.pid)
      sleep 5
      exit!(4)
    end
    parallelization.instance_variable_set(:@worker_pool, [worker_pid])

    sleep 0.25
    assert_true server.active_workers?

    # Schedule the kill AFTER shutdown begins, so it finds the worker still alive
    Thread.new do
      sleep 0.5
      Process.kill("KILL", worker_pid)
    end

    error = Timeout.timeout(3, Minitest::Assertion, "Expected shutdown to not hang") do
      assert_raises(RuntimeError) { parallelization.shutdown }
    end
    assert_includes error.message, "SIGKILL"
    assert_false server.active_workers?
  end

  test "shutdown handles workers that die with tests left in their queue" do
    skip "Process-based parallelization requires fork" unless Process.respond_to?(:fork)

    assert_shutdown_reports_test_of_dead_worker
  end

  test "shutdown handles workers that die with tests left in their queue with work stealing" do
    skip "Process-based parallelization requires fork" unless Process.respond_to?(:fork)

    assert_shutdown_reports_test_of_dead_worker(work_stealing: true)
  end

  test "shutdown reports the test of a dead worker to a verbose reporter" do
    skip "Process-based parallelization requires fork" unless Process.respond_to?(:fork)

    io = StringIO.new
    reporter = Minitest::CompositeReporter.new(Minitest::ProgressReporter.new(io, verbose: true))

    with_started_parallelization(1, {}) do |parallelization|
      parallelization << [ParallelizationDeadWorkerTest, "test_dies", reporter]

      Timeout.timeout(5, Minitest::Assertion, "Expected shutdown to not hang") { parallelization.shutdown }
    end

    assert_equal 2, io.string.scan("0.00 s = E").size
  end

  test "shutdown runs the tests of living workers when another worker dies" do
    skip "Process-based parallelization requires fork" unless Process.respond_to?(:fork)

    # Round-robin assignment gives the living worker 1 one test of its own.
    assert_shutdown_reports_test_of_dead_worker(workers: 2, passes: 1)
  end

  test "shutdown runs the tests of living workers when another worker dies with work stealing" do
    skip "Process-based parallelization requires fork" unless Process.respond_to?(:fork)

    IO.pipe do |reader, writer|
      # Worker 1 could steal test_dies, so it reads until every writer is closed.
      # Worker 0 never closes its writer, so that takes until it has died.
      wait_for_worker_0_to_die = ->(number) do
        if number == 1
          writer.close
          reader.read
        end
      end

      with_after_fork_hook(wait_for_worker_0_to_die) do
        # Worker 1 also steals the test left in the dead worker 0's queue.
        assert_shutdown_reports_test_of_dead_worker(workers: 2, work_stealing: true, passes: 2) { writer.close }
      end
    end
  end

  test "shutdown handles workers that die before start_worker" do
    skip "Process-based parallelization requires fork" unless Process.respond_to?(:fork)

    summary_reporter = Minitest::SummaryReporter.new(StringIO.new)
    reporter = Minitest::CompositeReporter.new(summary_reporter)

    with_started_parallelization(2, { 0 => -> { Process.kill("KILL", Process.pid) } }) do |parallelization|
      # Round-robin assignment gives each worker one test.
      parallelization << [ParallelizationDeadWorkerTest, "test_stranded", reporter]
      parallelization << [ParallelizationCleanupTest, "test_passes", reporter]

      Timeout.timeout(5, Minitest::Assertion, "Expected shutdown to not hang") { parallelization.shutdown }
    end

    # The test left in the dead worker's queue gets no result, but the
    # worker's exit fails the run.
    assert_equal 2, summary_reporter.count
    assert_equal 1, summary_reporter.results.size
    exit_failure = summary_reporter.results.first
    assert_equal "Parallelization worker 0", exit_failure.klass
    assert_includes exit_failure.failures.first.message, "SIGKILL"
  end

  test "shutdown handles workers that die before start_worker with work stealing" do
    skip "Process-based parallelization requires fork" unless Process.respond_to?(:fork)

    reporter = Minitest::CompositeReporter.new(Minitest::SummaryReporter.new(StringIO.new))
    dies = -> { Process.kill("KILL", Process.pid) }

    # A living worker would steal the tests of a dead one, so every worker dies.
    error = with_started_parallelization(2, { 0 => dies, 1 => dies }, work_stealing: true) do |parallelization|
      parallelization << [ParallelizationDeadWorkerTest, "test_stranded", reporter]
      parallelization << [ParallelizationCleanupTest, "test_passes", reporter]

      # No result was recorded, so the killed workers fail the run by raising.
      Timeout.timeout(5, Minitest::Assertion, "Expected shutdown to not hang") do
        assert_raises(RuntimeError) { parallelization.shutdown }
      end
    end
    assert_includes error.message, "worker 0: RuntimeError: worker exited unexpectedly"
    assert_includes error.message, "worker 1: RuntimeError: worker exited unexpectedly"
  end

  test "shutdown reports the test of a worker that starts late and dies in it" do
    skip "Process-based parallelization requires fork" unless Process.respond_to?(:fork)

    summary_reporter = Minitest::SummaryReporter.new(StringIO.new)
    reporter = Minitest::CompositeReporter.new(summary_reporter)

    # Worker 1 calls start_worker only after worker 0 has died in its test.
    with_started_parallelization(2, { 1 => -> { sleep 1 } }) do |parallelization|
      parallelization << [ParallelizationDeadWorkerTest, "test_dies", reporter]
      parallelization << [ParallelizationDeadWorkerTest, "test_dies_late", reporter]

      Timeout.timeout(5, Minitest::Assertion, "Expected shutdown to not hang") { parallelization.shutdown }
    end

    failures, exit_failures = summary_reporter.results.partition { |result| result.name.start_with?("test_") }
    assert_equal ["test_dies", "test_dies_late"], failures.map(&:name).sort
    failures.each do |failure|
      assert_includes failure.failures.first.message, "result not reported"
    end
    assert_equal ["Parallelization worker 0", "Parallelization worker 1"], exit_failures.map(&:klass).sort
  end

  test "shutdown fails the run when a worker's parallelize_setup raises LoadError" do
    skip "Process-based parallelization requires fork" unless Process.respond_to?(:fork)

    assert_shutdown_reports_worker_stopped_in_setup("LoadError: cannot load such file") do
      raise LoadError, "cannot load such file -- missing"
    end
  end

  test "shutdown fails the run when a worker's parallelize_setup calls exit" do
    skip "Process-based parallelization requires fork" unless Process.respond_to?(:fork)

    assert_shutdown_reports_worker_stopped_in_setup("SystemExit: exit") do
      exit
    end
  end

  test "shutdown fails the run when the parallelize_setup of every worker raises LoadError with work stealing" do
    skip "Process-based parallelization requires fork" unless Process.respond_to?(:fork)

    reporter = Minitest::CompositeReporter.new(Minitest::SummaryReporter.new(StringIO.new))
    started = File.join(Dir.mktmpdir, "started")
    hook = ->(_) do
      # Stop only once the parent has registered every worker.
      sleep 0.05 until File.exist?(started)
      raise LoadError, "cannot load such file -- missing"
    end

    # A living worker would steal the tests of a stopped one, so every worker stops.
    error = with_after_fork_hook(hook) do
      with_started_parallelization(2, {}, work_stealing: true) do |parallelization|
        parallelization << [ParallelizationCleanupTest, "test_passes", reporter]
        parallelization << [ParallelizationCleanupTest, "test_passes", reporter]
        FileUtils.touch(started)

        # No result was recorded, so the stopped workers fail the run by raising.
        Timeout.timeout(5, Minitest::Assertion, "Expected shutdown to not hang") do
          assert_raises(RuntimeError) { parallelization.shutdown }
        end
      end
    end
    assert_includes error.message, "worker 0: LoadError: cannot load such file"
    assert_includes error.message, "worker 1: LoadError: cannot load such file"
  end

  test "shutdown fails the run when a worker exits in a test" do
    skip "Process-based parallelization requires fork" unless Process.respond_to?(:fork)

    assert_shutdown_reports_worker_stopped_in_test("test_exits", "SystemExit: exit")
  end

  test "shutdown fails the run when every worker exits in a test with work stealing" do
    skip "Process-based parallelization requires fork" unless Process.respond_to?(:fork)

    assert_shutdown_reports_worker_stopped_in_test("test_exits", "SystemExit: exit", work_stealing: true)
  end

  test "shutdown fails the run when a worker is terminated in a test" do
    skip "Process-based parallelization requires fork" unless Process.respond_to?(:fork)

    assert_shutdown_reports_worker_stopped_in_test("test_is_terminated", "SignalException: SIGTERM")
  end

  test "shutdown fails the run when every worker is terminated in a test with work stealing" do
    skip "Process-based parallelization requires fork" unless Process.respond_to?(:fork)

    assert_shutdown_reports_worker_stopped_in_test("test_is_terminated", "SignalException: SIGTERM", work_stealing: true)
  end

  test "shutdown fails the run when the reporter raises" do
    skip "Process-based parallelization requires fork" unless Process.respond_to?(:fork)

    assert_shutdown_reports_worker_stopped_in_test("test_breaks_the_reporter", "reporter broke")
  end

  test "shutdown fails the run when the reporter raises for every worker with work stealing" do
    skip "Process-based parallelization requires fork" unless Process.respond_to?(:fork)

    assert_shutdown_reports_worker_stopped_in_test("test_breaks_the_reporter", "reporter broke", work_stealing: true)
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

  test "seeded distribution assigns tests to workers round-robin" do
    worker_count = 2

    # Simulate test collection
    tests = [
      ["TestClass1", "test_a", nil],
      ["TestClass1", "test_b", nil],
      ["TestClass2", "test_c", nil],
      ["TestClass2", "test_d", nil],
      ["TestClass3", "test_e", nil],
      ["TestClass3", "test_f", nil]
    ]

    # Mock seed and runnables before creating parallelization
    Minitest.stub :seed, 12345 do
      mock_runnable = Class.new do
        def self.runnable_methods
          ["test_a", "test_b"]
        end
      end

      Minitest::Runnable.stub :runnables, [mock_runnable, mock_runnable, mock_runnable] do
        with_parallelization(worker_count) do |parallelization|
          # Access the distributor through the server
          server = parallelization.instance_variable_get(:@queue_server)
          distributor = server.instance_variable_get(:@distributor)

          # Verify it's a seeded distributor
          assert_instance_of ActiveSupport::Testing::Parallelization::RoundRobinDistributor, distributor

          # Enqueue tests - they'll be distributed round-robin immediately
          tests.each { |test| parallelization << test }

          # Close distributor to signal no more tests will come
          distributor.close

          # Collect tests from each worker by calling take
          worker_0_tests = []
          worker_1_tests = []

          # Drain worker 0's queue - should get tests at indexes 0, 2, 4
          while test = distributor.take(worker_id: 0)
            worker_0_tests << test
          end

          # Drain worker 1's queue - should get tests at indexes 1, 3, 5
          while test = distributor.take(worker_id: 1)
            worker_1_tests << test
          end

          # Verify all tests were distributed
          assert_equal tests.size, worker_0_tests.size + worker_1_tests.size

          # Verify round-robin distribution (each worker gets 3 tests)
          assert_equal 3, worker_0_tests.size
          assert_equal 3, worker_1_tests.size
        end
      end
    end
  end

  test "seeded distribution produces same assignment with same seed" do
    worker_count = 2
    tests = [
      ["TestClass1", "test_a", nil],
      ["TestClass1", "test_b", nil],
      ["TestClass2", "test_c", nil],
      ["TestClass2", "test_d", nil]
    ]

    mock_runnable = Class.new do
      def self.runnable_methods
        ["test_a", "test_b"]
      end
    end

    # Run with same seed twice
    seed = 54321
    distributions = 2.times.map do
      Minitest.stub :seed, seed do
        Minitest::Runnable.stub :runnables, [mock_runnable, mock_runnable] do
          with_parallelization(worker_count) do |parallelization|
            # Enqueue tests in same order (they arrive pre-shuffled from Minitest)
            tests.each { |test| parallelization << test }

            server = parallelization.instance_variable_get(:@queue_server)
            distributor = server.instance_variable_get(:@distributor)

            # Close to signal no more tests
            distributor.close

            # Drain all tests from all workers
            all_tests = []
            worker_count.times do |worker_id|
              while test = distributor.take(worker_id: worker_id)
                all_tests << [worker_id, test[0..1]]
              end
            end

            all_tests
          end
        end
      end
    end

    # Verify both runs have identical distribution
    assert_equal distributions[0], distributions[1]
  end

  test "seeded distribution produces different assignment with different seed" do
    worker_count = 2

    mock_runnable = Class.new do
      def self.runnable_methods
        ["test_a", "test_b"]
      end
    end

    # Run with different seeds - this simulates Minitest shuffling tests differently
    distributions = [12345, 67890].map do |seed|
      Minitest.stub :seed, seed do
        Minitest::Runnable.stub :runnables, [mock_runnable, mock_runnable] do
          with_parallelization(worker_count) do |parallelization|
            # Simulate tests arriving in different order based on seed
            # In reality, Minitest would shuffle these differently
            tests = [
              ["TestClass1", "test_a", nil],
              ["TestClass1", "test_b", nil],
              ["TestClass2", "test_c", nil],
              ["TestClass2", "test_d", nil]
            ].shuffle(random: Random.new(seed))

            tests.each { |test| parallelization << test }

            server = parallelization.instance_variable_get(:@queue_server)
            distributor = server.instance_variable_get(:@distributor)

            # Close to signal no more tests
            distributor.close

            # Capture which tests each worker gets, preserving order
            worker_tests = {}
            worker_count.times do |worker_id|
              worker_tests[worker_id] = []
              while test = distributor.take(worker_id: worker_id)
                worker_tests[worker_id] << test[0..1]
              end
            end

            worker_tests
          end
        end
      end
    end

    # Verify different seeds produce different test assignments
    # Different seeds -> different Minitest shuffling -> different round-robin distribution
    assert_not_equal distributions[0], distributions[1]
  end

  test "default uses seeded distributor without work stealing" do
    mock_runnable = Class.new do
      def self.runnable_methods
        ["test_a"]
      end
    end

    Minitest::Runnable.stub :runnables, [mock_runnable] do
      with_parallelization(2) do |parallelization|
        server = parallelization.instance_variable_get(:@queue_server)
        distributor = server.instance_variable_get(:@distributor)

        # Verify it's a seeded distributor
        assert_instance_of ActiveSupport::Testing::Parallelization::RoundRobinDistributor, distributor
      end
    end
  end

  test "work_stealing: true uses seeded distributor with work stealing" do
    mock_runnable = Class.new do
      def self.runnable_methods
        ["test_a"]
      end
    end

    Minitest::Runnable.stub :runnables, [mock_runnable] do
      with_parallelization(2, work_stealing: true) do |parallelization|
        server = parallelization.instance_variable_get(:@queue_server)
        distributor = server.instance_variable_get(:@distributor)

        # Verify it's a round robin work stealing distributor
        assert_instance_of ActiveSupport::Testing::Parallelization::RoundRobinWorkStealingDistributor, distributor
      end
    end
  end

  test "thread pool executor uses seeded distributor by default" do
    mock_runnable = Class.new do
      def self.runnable_methods
        ["test_a"]
      end
    end

    Minitest.stub :seed, 12345 do
      Minitest::Runnable.stub :runnables, [mock_runnable] do
        executor = ActiveSupport::Testing::Parallelization::ThreadPoolExecutor.new(
          size: 2,
          distributor: ActiveSupport::Testing::Parallelization::RoundRobinDistributor.new(worker_count: 2)
        )

        # Verify the executor has the right interface
        assert_respond_to executor, :start
        assert_respond_to executor, :<<
        assert_respond_to executor, :shutdown
        assert_equal 2, executor.size
      end
    end
  end

  test "shutdown records an error when a worker's parallelize_teardown raises" do
    skip "Process-based parallelization requires fork" unless Process.respond_to?(:fork)

    assert_cleanup_error_is_recorded_as_failed_result
  end

  test "shutdown still runs shutdown hooks when a worker error cannot be recorded" do
    skip "Process-based parallelization requires fork" unless Process.respond_to?(:fork)

    assert_parent_hooks_run_when_worker_error_cannot_be_recorded
  end

  test "shutdown fails the run when a worker's parallelize_teardown fails an assertion" do
    skip "Process-based parallelization requires fork" unless Process.respond_to?(:fork)

    assert_failed_worker_exit_is_recorded_as_failed_result("exit 1") do
      raise Minitest::Assertion, "teardown assertion failed"
    end
  end

  test "shutdown fails the run when a worker's parallelize_teardown raises NotImplementedError" do
    skip "Process-based parallelization requires fork" unless Process.respond_to?(:fork)

    assert_failed_worker_exit_is_recorded_as_failed_result("exit 1") do
      raise NotImplementedError, "not implemented"
    end
  end

  test "shutdown fails the run when a worker's parallelize_teardown calls exit!" do
    skip "Process-based parallelization requires fork" unless Process.respond_to?(:fork)

    assert_failed_worker_exit_is_recorded_as_failed_result("exit 3") do
      exit!(3)
    end
  end

  test "shutdown fails the run when a worker is killed after its last result" do
    skip "Process-based parallelization requires fork" unless Process.respond_to?(:fork)

    assert_failed_worker_exit_is_recorded_as_failed_result("SIGKILL") do
      Process.kill("KILL", Process.pid)
      sleep
    end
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

  test "a worker without tests left stops while another worker still has tests" do
    summary_reporter = Minitest::SummaryReporter.new(StringIO.new)
    reporter = Minitest::CompositeReporter.new(summary_reporter)

    Dir.mktmpdir do |dir|
      stopped = File.join(dir, "stopped")
      ActiveSupport::Testing::Parallelization.run_cleanup_hook { |number| FileUtils.touch(stopped) if number == 1 }

      ParallelizationWaitingTest.with(stopped_path: stopped) do
        with_parallelization(2) do |parallelization|
          parallelization.start
          # Round-robin assignment gives worker 0 the first and the last test.
          parallelization << [ParallelizationWaitingTest, "test_waits_for_the_other_worker", reporter]
          parallelization << [ParallelizationCleanupTest, "test_passes", reporter]
          parallelization << [ParallelizationCleanupTest, "test_passes", reporter]
        end
      end
    end

    assert_equal 3, summary_reporter.count
    assert_empty summary_reporter.results
  ensure
    ActiveSupport::Testing::Parallelization.class_variable_get(:@@run_cleanup_hooks).pop
  end

  private
    def assert_shutdown_reports_test_of_dead_worker(workers: 1, work_stealing: false, passes: 0)
      summary_reporter = Minitest::SummaryReporter.new(StringIO.new)
      reporter = Minitest::CompositeReporter.new(summary_reporter)

      parallelization = ActiveSupport::Testing::Parallelization.new(workers, work_stealing: work_stealing)
      parallelization.start
      parallelization << [ParallelizationDeadWorkerTest, "test_dies", reporter]
      workers.times do
        parallelization << [ParallelizationDeadWorkerTest, "test_stranded", reporter]
      end

      yield if block_given?

      Timeout.timeout(5, Minitest::Assertion, "Expected shutdown to not hang") { parallelization.shutdown }

      # The test the worker was running, and the worker's own exit.
      assert_equal passes + 2, summary_reporter.count
      assert_equal 2, summary_reporter.results.size
      failure, exit_failure = summary_reporter.results
      assert_equal "test_dies", failure.name
      assert_includes failure.failures.first.message, "result not reported"
      assert_equal "Parallelization worker 0", exit_failure.klass
      assert_includes exit_failure.failures.first.message, "SIGKILL"
    ensure
      parallelization&.instance_variable_get(:@worker_pool)&.each do |pid|
        Process.kill("KILL", pid)
        Process.waitpid(pid)
      rescue Errno::ESRCH, Errno::ECHILD
        nil
      end
      DRb.stop_service
    end

    def assert_shutdown_reports_worker_stopped_in_setup(message, &stop)
      summary_reporter = Minitest::SummaryReporter.new(StringIO.new)
      reporter = Minitest::CompositeReporter.new(summary_reporter)
      started = File.join(Dir.mktmpdir, "started")
      hook = ->(number) do
        if number == 1
          # Stop only once the parent has registered the worker.
          sleep 0.05 until File.exist?(started)
          stop.call
        end
      end

      with_after_fork_hook(hook) do
        with_started_parallelization(2, {}) do |parallelization|
          # Round-robin assignment gives each worker one test.
          parallelization << [ParallelizationCleanupTest, "test_passes", reporter]
          parallelization << [ParallelizationDeadWorkerTest, "test_stranded", reporter]
          FileUtils.touch(started)

          Timeout.timeout(5, Minitest::Assertion, "Expected shutdown to not hang") { parallelization.shutdown }
        end
      end

      # The test left in the stopped worker's queue gets no result, but the
      # reason the worker stopped fails the run, reported once.
      assert_not summary_reporter.passed?
      assert_equal 1, summary_reporter.results.size
      failure = summary_reporter.results.first
      assert_equal "Parallelization worker 1", failure.klass
      assert_includes failure.failures.first.message, message
    end

    def assert_shutdown_reports_worker_stopped_in_test(name, message, work_stealing: false)
      summary_reporter = Minitest::SummaryReporter.new(StringIO.new)
      reporter = ParallelizationBrokenReporter.new(summary_reporter)

      # Round-robin assignment gives each worker one of the first two tests
      # and one of the last two. Without work stealing only worker 0 stops;
      # with it a living worker would steal the tests of a stopped one, so
      # both stop.
      second = work_stealing ? [ParallelizationDeadWorkerTest, name] : [ParallelizationCleanupTest, "test_passes"]

      with_started_parallelization(2, {}, work_stealing: work_stealing) do |parallelization|
        parallelization << [ParallelizationDeadWorkerTest, name, reporter]
        parallelization << [*second, reporter]
        parallelization << [ParallelizationDeadWorkerTest, "test_stranded", reporter]
        parallelization << [ParallelizationDeadWorkerTest, "test_stranded", reporter]

        Timeout.timeout(5, Minitest::Assertion, "Expected shutdown to not hang") { parallelization.shutdown }
      end

      assert_not summary_reporter.passed?
      stopped = work_stealing ? ["Parallelization worker 0", "Parallelization worker 1"] : ["Parallelization worker 0"]
      worker_failures = summary_reporter.results.select { |result| result.klass.start_with?("Parallelization worker") }
      assert_equal stopped, worker_failures.map(&:klass).sort
      worker_failures.each do |failure|
        assert_includes failure.failures.first.message, message
      end
    end

    def with_after_fork_hook(hook)
      ActiveSupport::Testing::Parallelization.after_fork_hooks << hook
      yield
    ensure
      ActiveSupport::Testing::Parallelization.after_fork_hooks.delete(hook)
    end

    def assert_cleanup_error_is_recorded_as_failed_result
      parent_cleanup_called = false
      ActiveSupport::Testing::Parallelization.shutdown_hook { parent_cleanup_called = true }
      ActiveSupport::Testing::Parallelization.run_cleanup_hook do |worker|
        raise "cleanup failed in worker #{worker}"
      end

      summary_reporter = Minitest::SummaryReporter.new(StringIO.new)
      reporter = Minitest::CompositeReporter.new(summary_reporter)

      parallelization = ActiveSupport::Testing::Parallelization.new(1)
      parallelization.start
      parallelization << [ParallelizationCleanupTest, "test_passes", reporter]
      parallelization.shutdown

      assert parent_cleanup_called, "shutdown hooks should still run in the parent"
      assert_equal 2, summary_reporter.count
      assert_equal 1, summary_reporter.results.size
      failure = summary_reporter.results.last
      assert_equal "parallelize_teardown", failure.name
      assert_equal "Parallelization worker 0", failure.klass
      assert_includes failure.failures.first.message, "cleanup failed in worker 0"
    ensure
      ActiveSupport::Testing::Parallelization.class_variable_get(:@@run_cleanup_hooks).pop
      ActiveSupport::Testing::Parallelization.class_variable_get(:@@shutdown_hooks).pop
    end

    def assert_parent_hooks_run_when_worker_error_cannot_be_recorded
      parent_cleanup_called = false
      ActiveSupport::Testing::Parallelization.shutdown_hook { parent_cleanup_called = true }
      ActiveSupport::Testing::Parallelization.run_cleanup_hook do |worker|
        raise "cleanup failed in worker #{worker}"
      end

      parallelization = ActiveSupport::Testing::Parallelization.new(1)
      parallelization.start

      error = nil
      Timeout.timeout(5, Minitest::Assertion, "Expected shutdown to not hang") do
        error = assert_raises(RuntimeError) { parallelization.shutdown }
      end
      assert_includes error.message, "parallelize_teardown failed"
      assert parent_cleanup_called, "shutdown hooks should still run in the parent"
    ensure
      ActiveSupport::Testing::Parallelization.class_variable_get(:@@run_cleanup_hooks).pop
      ActiveSupport::Testing::Parallelization.class_variable_get(:@@shutdown_hooks).pop
    end

    def assert_failed_worker_exit_is_recorded_as_failed_result(status, &worker_cleanup)
      parent_cleanup_called = false
      ActiveSupport::Testing::Parallelization.shutdown_hook { parent_cleanup_called = true }
      ActiveSupport::Testing::Parallelization.run_cleanup_hook do
        # The worker prints the uncaught exception it dies with.
        $stderr.reopen(File::NULL)
        worker_cleanup.call
      end

      summary_reporter = Minitest::SummaryReporter.new(StringIO.new)
      reporter = Minitest::CompositeReporter.new(summary_reporter)

      parallelization = ActiveSupport::Testing::Parallelization.new(1)
      parallelization.start
      parallelization << [ParallelizationCleanupTest, "test_passes", reporter]
      Timeout.timeout(5, Minitest::Assertion, "Expected shutdown to not hang") { parallelization.shutdown }

      assert parent_cleanup_called, "shutdown hooks should still run in the parent"
      assert_equal 2, summary_reporter.count
      assert_equal 1, summary_reporter.results.size
      failure = summary_reporter.results.last
      assert_equal "parallelize_teardown", failure.name
      assert_equal "Parallelization worker 0", failure.klass
      assert_includes failure.failures.first.message, "worker exited unexpectedly"
      assert_includes failure.failures.first.message, status
    ensure
      ActiveSupport::Testing::Parallelization.class_variable_get(:@@run_cleanup_hooks).pop
      ActiveSupport::Testing::Parallelization.class_variable_get(:@@shutdown_hooks).pop
      parallelization&.instance_variable_get(:@worker_pool)&.each do |pid|
        Process.kill("KILL", pid)
        Process.waitpid(pid)
      rescue Errno::ESRCH, Errno::ECHILD
        nil
      end
      DRb.stop_service
    end

    def with_started_parallelization(workers, before_start, work_stealing: false)
      # Each worker runs its hook in before_start, by worker number, before
      # it calls start_worker. The workers are killed once the block returns.
      worker_class = ActiveSupport::Testing::Parallelization::Worker
      new_worker = worker_class.method(:new)
      parallelization = ActiveSupport::Testing::Parallelization.new(workers, work_stealing: work_stealing)

      worker_class.stub(:new, ->(number, url) {
        worker = new_worker.call(number, url)
        if hook = before_start[number]
          worker.extend(ParallelizationWorkerStartHook)
          worker.before_start = hook
        end
        worker
      }) do
        parallelization.start
      end

      yield parallelization
    ensure
      parallelization&.instance_variable_get(:@worker_pool)&.each do |pid|
        Process.kill("KILL", pid)
        Process.waitpid(pid)
      rescue Errno::ESRCH, Errno::ECHILD
        nil
      end
      DRb.stop_service
    end

    def with_parallelization(*args, **kwargs)
      parallelization = ActiveSupport::Testing::Parallelization.new(*args, **kwargs)
      yield parallelization
    ensure
      parallelization&.shutdown
    end
end
