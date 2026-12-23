# frozen_string_literal: true

require_relative "abstract_unit"
require_relative "file_update_checker_shared_tests"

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

  test "detects files in directories that are created later" do
    dir = tmpfile("later")
    checker = settled_checker([], dir => :rb)

    FileUtils.mkdir_p(File.join(dir, "nested", "deeply"))
    assert_updates(checker, 0)

    touch(File.join(dir, "nested", "deeply", "foo.rb"))
    assert_updates(checker, 1)

    FileUtils.rm_r(dir)
    assert_updates(checker, 1)
  end

  test "executes with the files and entries that exist at that time" do
    @updates = 0
    touch(tmpfile("listed.rb"))
    mkdir(tmpfile("dir"))
    touch(tmpfile("dir/foo.rb"))
    checker = settled_checker([tmpfile("listed.rb")], tmpfile("dir") => ["rb"])

    [tmpfile("listed.rb"), tmpfile("dir/foo.rb")].each do |file|
      rm_f(file)
      checker.execute
      assert_not checker.updated?

      touch(file)
      assert checker.updated?
      checker.execute
      assert_not checker.updated?
    end
  end

  test "detects files that are listed and created later" do
    checker = settled_checker([tmpfile("foo.rb")])

    touch(tmpfile("foo.rb"))
    assert_updates(checker, 1)

    rm_f(tmpfile("foo.rb"))
    assert_updates(checker, 1)
  end

  test "detects edits of files in a directory that did not change" do
    subdir = tmpfile("subdir")
    mkdir(subdir)
    touch([tmpfile("foo.rb"), File.join(subdir, "bar.rb")])
    checker = settled_checker([], tmpdir => :rb)

    sleep 0.1
    File.write(File.join(subdir, "bar.rb"), "edited")
    assert_updates(checker, 1)
  end

  test "detects added and removed files in nested directories" do
    subdir = File.join(tmpdir, "a", "b")
    FileUtils.mkdir_p(subdir)
    touch(tmpfile("foo.rb"))
    checker = settled_checker([], tmpdir => :rb)

    FileUtils.cp(tmpfile("foo.rb"), File.join(subdir, "bar.rb"), preserve: true)
    assert_updates(checker, 1)

    File.delete(File.join(subdir, "bar.rb"))
    assert_updates(checker, 1)

    FileUtils.mkdir_p(File.join(subdir, "c", "d"))
    assert_updates(checker, 0)

    FileUtils.cp(tmpfile("foo.rb"), File.join(subdir, "c", "d", "bar.rb"), preserve: true)
    assert_updates(checker, 1)

    FileUtils.rm_r(subdir)
    assert_updates(checker, 1)
  end

  test "detects files that are moved into and out of a watched directory" do
    watched = tmpfile("watched")
    other = tmpfile("other")
    mkdir([watched, other])
    touch([File.join(watched, "foo.rb"), File.join(other, "bar.rb")])
    checker = settled_checker([], watched => :rb)

    File.rename(File.join(other, "bar.rb"), File.join(watched, "bar.rb"))
    assert_updates(checker, 1)

    File.rename(File.join(watched, "bar.rb"), File.join(watched, "bar.txt"))
    assert_updates(checker, 1)

    File.rename(File.join(watched, "bar.txt"), File.join(watched, "bar.rb"))
    assert_updates(checker, 1)

    File.rename(watched, other + "/watched")
    assert_updates(checker, 1)
  end

  test "detects files that are renamed in a directory watched for any extension" do
    touch(tmpfile("foo.rb"))
    subdir = tmpfile("subdir")
    mkdir(subdir)
    touch(File.join(subdir, "bar.rb"))
    checker = settled_checker([], tmpdir => [])

    sleep 0.1
    File.rename(File.join(subdir, "bar.rb"), File.join(subdir, "baz.rb"))
    assert_updates(checker, 1)
  end

  test "detects a file that replaces another one" do
    touch(tmpfile("foo.rb"))
    checker = settled_checker([], tmpdir => :rb)

    touch(tmpfile("foo.rb~"))
    File.rename(tmpfile("foo.rb~"), tmpfile("foo.rb"))
    assert_updates(checker, 1)
  end

  test "detects added files if the mtime of their directory is restored" do
    subdir = tmpfile("subdir")
    mkdir(subdir)
    checker = settled_checker([], tmpdir => :rb)

    mtime = File.mtime(subdir)
    touch(File.join(subdir, "foo.rb"))
    File.utime(mtime, mtime, subdir)
    assert_updates(checker, 1)
  end

  test "detects changes through symbolic links" do
    skip "symbolic links are not supported" if Gem.win_platform?

    release1, release2, current, target = %w(release1 release2 current target.rb).map { |name| tmpfile(name) }
    mkdir([release1, release2])
    touch(target)
    File.symlink(target, File.join(release1, "link.rb"))
    File.symlink(release1, current)
    checker = settled_checker([], current => :rb)

    touch(target)
    assert_updates(checker, 1)

    touch(File.join(release1, "foo.rb"))
    assert_updates(checker, 1)

    File.unlink(current)
    File.symlink(release2, current)
    assert_updates(checker, 1)

    touch(File.join(release2, "foo.rb"))
    assert_updates(checker, 1)
  end

  test "detects files that are added right after a check" do
    checker = new_checker([], tmpdir => :rb) { }

    20.times do |i|
      checker.updated?
      File.write(tmpfile("#{i}.rb"), "")
      assert checker.execute_if_updated
    end
  end

  test "does not rely on the times of a directory that changed just now" do
    checker = new_checker([], tmpdir => :rb) { }
    2.times { assert_reads_directories(checker) }

    checker = settled_checker([], tmpdir => :rb)
    @updates = 0
    assert_does_not_read_directories(checker)
    touch(tmpfile("foo.rb"))
    assert checker.execute_if_updated
    2.times { assert_reads_directories(checker) }
  end

  test "detects files whose mtime in the future becomes past" do
    touch(tmpfiles)
    checker = settled_checker([], tmpdir => :rb)

    time = Time.now + 1
    File.utime(time, time, tmpfiles[0])
    assert_not checker.updated?

    sleep 1.1
    assert_updates(checker, 1)
  end

  test "always reads the directories if entries outside of them may match" do
    mkdir([tmpfile("app1"), tmpfile("app2")])

    [tmpfile("app[12]"), tmpfile("app?")].each do |pattern|
      checker = settled_checker([], pattern => :rb)
      assert_reads_directories(checker)

      FileUtils.touch(tmpfile("app2/foo.rb"))
      assert_updates(checker, 1)
      FileUtils.rm(tmpfile("app2/foo.rb"))
    end
  end

  test "always reads the directories of file systems that may cache their times" do
    checker = new_checker([], tmpdir => :rb) { @updates += 1 }
    checker.stub(:local_device?, false) do
      settle { 3.times { checker.updated? } }
      assert_reads_directories(checker)

      touch(tmpfile("foo.rb"))
      assert_updates(checker, 1)
    end
  end

  private
    # Returns a checker that relies on the times of the directories.
    def settled_checker(files = [], dirs = {})
      new_checker(files, dirs) { @updates += 1 }.tap do |checker|
        settle { 2.times { assert_not checker.updated? } }
      end
    end

    # Checks more than once, so that the checker settles again.
    def assert_updates(checker, count)
      @updates = 0
      settle { 5.times { checker.execute_if_updated } }
      assert_equal count, @updates
    end

    def settle(&block)
      sleep 0.05
      stub_const(ActiveSupport::FileUpdateChecker, :SETTLE_TIME, 0.02, &block)
      sleep 0.05
    end

    def assert_reads_directories(checker)
      assert_operator count_directory_reads { assert_not checker.updated? }, :>, 0
    end

    def assert_does_not_read_directories(checker)
      assert_equal 0, count_directory_reads { assert_not checker.updated? }
    end

    def count_directory_reads(&block)
      count = 0
      original = Dir.method(:[])
      Dir.stub(:[], ->(*args) { count += 1; original.call(*args) }, &block)
      count
    end
end
