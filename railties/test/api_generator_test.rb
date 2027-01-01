# frozen_string_literal: true

require "abstract_unit"
require "tmpdir"

class APIGeneratorTest < ActiveSupport::TestCase
  test "inline RBS signatures are not rendered as method documentation" do
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "query.rb"), <<~RUBY)
        class Query
          # Counts matching records.
          #
          #: (String | Array[top]) -> Integer
          def count(sql)
          end
        end
      RUBY

      assert system({ "BUNDLE_GEMFILE" => Bundler.default_gemfile.to_s },
        Gem.ruby, "-rbundler/setup", "-rrdoc/rdoc", "-rrails/api/generator", Gem.bin_path("rdoc", "rdoc"),
        "--quiet", "--markup=markdown", "-f", "api", "-T", "rails", "-o", "doc", "query.rb", chdir: dir)

      page = Nokogiri::HTML(File.read(File.join(dir, "doc/classes/Query.html")))
      description = page.at_css("#method-i-count ~ .description")
      assert_equal "Counts matching records.", description.text.strip
      assert_nil description.at_css('a[href="top"]')
    end
  end
end
