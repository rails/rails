# frozen_string_literal: true

require "abstract_unit"
require "rails/code_statistics"

class CodeStatisticsTest < ActiveSupport::TestCase
  def setup
    @tmp_path = File.expand_path("fixtures/tmp", __dir__)
    @dir_js   = File.join(@tmp_path, "lib.js")
    FileUtils.mkdir_p(@dir_js)
  end

  def teardown
    FileUtils.rm_rf(@tmp_path)
  end

  test "register directories" do
    Rails::CodeStatistics.register_directory("My Directory", "path/to/dir")
    assert Rails::CodeStatistics.directories.include?(["My Directory", "path/to/dir"])
    assert_not Rails::CodeStatistics.test_types.include?("My Directory")
  ensure
    Rails::CodeStatistics.directories.delete(["My Directory", "path/to/dir"])
  end

  test "register test directories" do
    Rails::CodeStatistics.register_directory("Model specs", "spec/models", test_directory: true)
    assert Rails::CodeStatistics.test_types.include?("Model specs")
  ensure
    Rails::CodeStatistics.test_types.delete("Model specs")
  end

  test "register test extensions" do
    Rails::CodeStatistics.register_extension("slim")
    assert Rails::CodeStatistics.pattern.to_s.include?("slim")
  ensure
    Rails::CodeStatistics.extensions = Rails::CodeStatistics::EXTENSIONS
    Rails::CodeStatistics.pattern = Rails::CodeStatistics::PATTERN
  end

  test "counts files with literal registered extensions" do
    Rails::CodeStatistics.with(extensions: Rails::CodeStatistics.extensions, pattern: Rails::CodeStatistics.pattern) do
      Rails::CodeStatistics.register_extension("blade.php")
      Rails::CodeStatistics.register_extension("c++")

      File.write(File.join(@tmp_path, "index.blade.php"), "template\n")
      File.write(File.join(@tmp_path, "native.c++"), "source\n")
      output = capture(:stdout) { Rails::CodeStatistics.new(["Custom", @tmp_path]).to_s }

      assert_includes output, "Code LOC: 2 "
      assert_no_match Rails::CodeStatistics.pattern, "index.bladeXphp"
      assert_no_match Rails::CodeStatistics.pattern, ".native.c++"
    end
  end

  test "ignores directories that happen to have source files extensions" do
    assert_nothing_raised do
      @code_statistics = Rails::CodeStatistics.new(["tmp dir", @tmp_path])
    end
  end

  test "ignores hidden files" do
    File.write File.join(@tmp_path, ".example.rb"), <<-CODE
      def foo
        puts 'foo'
      end
    CODE

    assert_nothing_raised do
      Rails::CodeStatistics.new(["hidden file", @tmp_path])
    end
  end
end
