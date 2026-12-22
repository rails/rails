# frozen_string_literal: true

require "abstract_unit"
require "rails/generators/test_case"
require "tmpdir"

class GemAssertionsTest < Rails::Generators::TestCase
  def setup
    self.destination_root = Dir.mktmpdir
    super
  end

  teardown { FileUtils.remove_entry(destination_root) }

  def test_matches_literal_names_and_versions_inside_blocks
    write_gemfile <<~RUBY
      group :development do
        platforms :ruby do
          gem(
            'example.gem',
            '>= 1',
            '< 2'
          )
        end
      end
      gem "other"
    RUBY

    assert_gems "other", "example.gem" => [">= 1", "< 2"]
    assert_no_gems "exampleXgem", "missing"
    assert_raises(Minitest::Assertion) { assert_gem "example.gem", ">= 1" }
    assert_raises(Minitest::Assertion) { assert_no_gem "example.gem" }
  end

  def test_matches_versions_declared_as_an_array
    write_gemfile <<~RUBY
      gem "example", [">= 1", "< 2"], require: false
    RUBY

    assert_gem "example", [">= 1", "< 2"]
  end

  def test_matches_options_after_versions_in_any_order
    write_gemfile <<~RUBY
      gem 'example', '~> 1', platforms: %i[ruby jruby], require: false, group: :development
    RUBY

    assert_gem "example", "~> 1"
    assert_gem "example", require: false, platforms: [:ruby, :jruby]
    assert_raises(Minitest::Assertion) { assert_gem "example", require: true }
  end

  def test_does_not_mutate_constraints_or_discard_a_constraint_for_a_positional_name
    write_gemfile <<~RUBY
      gem "example", "~> 1"
    RUBY

    constraints = { "example" => "~> 1" }.freeze
    assert_gems "example", constraints
    assert_gems constraints
    assert_raises(Minitest::Assertion) { assert_gems "example", "example" => "~> 2" }
  end

  def test_does_not_evaluate_gemfile_or_match_comments_strings_and_calls_with_receivers
    write_gemfile <<~RUBY
      raise "The Gemfile should not be evaluated"
      # gem "commented"
      =begin
      gem "block_commented"
      =end
      text = <<~TEXT
        gem "in_string"
      TEXT
      other.gem "with_receiver"
      gem name
      gem "actual"
    RUBY

    assert_gem "actual"
    assert_no_gems "commented", "block_commented", "in_string", "with_receiver"
    assert_raises(Minitest::Assertion) { assert_gem "block_commented" }
  end

  private
    def write_gemfile(contents)
      File.write(File.join(destination_root, "Gemfile"), contents)
    end
end
