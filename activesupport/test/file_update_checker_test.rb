# frozen_string_literal: true

require_relative "abstract_unit"
require_relative "file_update_checker_shared_tests"
require "concurrent/array"
require "concurrent/atomic/count_down_latch"

class FileUpdateCheckerTest < ActiveSupport::TestCase
  include FileUpdateCheckerSharedTests

  def new_checker(files = [], dirs = {}, &block)
    ActiveSupport::FileUpdateChecker.new(files, dirs, &block)
  end

  def touch(files)
    sleep 0.1 # let's wait a bit to ensure there's a new mtime
    super
  end

  test "should not reload files that appear in the future due to time travel" do
    i = 0

    checker = new_checker(tmpfiles) { i += 1 }
    touch(tmpfiles)

    assert_true checker.execute_if_updated
    assert_equal 1, i

    original_last_update_at = checker.instance_variable_get(:@last_update_at)
    assert original_last_update_at > Time.utc(2020, 1, 1), "Expected @last_update_at to be recent"

    # Travel to the past, making current files appear to be in the future
    travel_to Time.utc(2020, 1, 1) do
      # With the old implementation with Time.new, this would corrupt @last_update_at to Time.at(0)
      # because max_mtime would use stubbed Time.now and skip all files as "future" in max_mtime, returning nil.
      # With Process.clock_gettime, the state should be preserved during time travel.
      checker.execute
    end

    assert_false checker.updated?, "Should not reload after time travel when state is preserved"

    assert_false checker.execute_if_updated

    final_state = checker.instance_variable_get(:@last_update_at)
    assert_not_equal Time.at(0), final_state,
      "State should not be corrupted after time travel"

    touch(tmpfiles)
    assert_true checker.execute_if_updated
    assert_equal 3, i
  end

  test "should read files in threads only when most of them are slow to read" do
    mtimes = create_files(40)
    files = mtimes.keys
    checker = new_checker(files) { }

    two_reading = Concurrent::CountDownLatch.new(2)
    at_the_same_time = -> { two_reading.count_down; two_reading.wait(5) || raise("Only one thread is reading") }
    with_mtimes(mtimes, reading: at_the_same_time) { checker.updated? }
    assert_equal 9, @readers.uniq.size
    assert_operator @readers.size, :<=, 43

    files.each_slice(14) do |third|
      with_mtimes(mtimes, slow: files - third) { checker.updated? }
      assert_equal 9, @readers.uniq.size

      with_mtimes(mtimes, slow: third) { checker.updated? }
      assert_equal [Thread.current], @readers.uniq
    end
  end

  test "should notice a change in any of the files that are slow to read" do
    mtimes = create_files(20)
    checker = new_checker(mtimes.keys) { }

    with_mtimes(mtimes) do
      mtimes.each_key.with_index(1) do |file, i|
        mtimes[file] = Time.at(i)
        assert checker.execute_if_updated, "Expected a change of #{file} to be noticed"
        assert_not checker.updated?
      end

      mtimes[mtimes.keys.last] = Time.now + 3600
      assert_not checker.updated?
    end
  end

  test "should raise when a file that is slow to read disappears" do
    mtimes = create_files(20)
    checker = new_checker(mtimes.keys) { }
    mtimes.delete(mtimes.keys[1])

    _, err = capture_io do
      with_mtimes(mtimes) { assert_raises(Errno::ENOENT) { checker.updated? } }
    end
    assert_empty err
    assert_equal [Thread.current], @readers.uniq.select(&:alive?)
  end

  test "should not leave threads behind when interrupted" do
    mtimes = create_files(20)
    checker = new_checker(mtimes.keys) { }

    assert_raises(Timeout::Error) do
      Timeout.timeout(0.1) { with_mtimes(mtimes, reading: -> { sleep }) { checker.updated? } }
    end
    assert_equal [Thread.current], @readers.uniq.select(&:alive?)
  end

  test "should read files that are slow to read when no thread can be created" do
    mtimes = create_files(20)
    checker = new_checker(mtimes.keys) { }
    mtimes[mtimes.keys.last] = Time.at(1)

    Thread.stub(:new, -> { raise ThreadError }) do
      with_mtimes(mtimes) { assert checker.updated? }
    end
  end

  private
    def create_files(count)
      files = Array.new(count) { |i| tmpfile("#{i}.rb") }
      FileUtils.touch(files, mtime: Time.at(0))
      files.index_with(Time.at(0))
    end

    # Runs the block with these mtimes. For the thread that checks them, reading one of
    # the `slow` files takes half a millisecond, and another one five microseconds. The
    # other threads call `reading`.
    def with_mtimes(mtimes, slow: mtimes.keys, reading: nil, &block)
      @readers, checking, elapsed = Concurrent::Array.new, Thread.current, 0
      clock_gettime = Process.method(:clock_gettime)

      clock = ->(id, *unit) do
        id == Process::CLOCK_MONOTONIC && Thread.current == checking ? elapsed : clock_gettime.call(id, *unit)
      end
      mtime = ->(path) do
        @readers << Thread.current
        if Thread.current == checking
          elapsed += slow.include?(path) ? 0.0005 : 0.000005
        else
          reading&.call
        end
        mtimes.fetch(path) { raise Errno::ENOENT, path }
      end

      Process.stub(:clock_gettime, clock) { File.stub(:mtime, mtime, &block) }
    end
end
