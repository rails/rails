# frozen_string_literal: true

require "abstract_unit"
require "rails/source_annotation_extractor"
require "tmpdir"

class SourceAnnotationExtractorTest < ActiveSupport::TestCase
  test "annotations extracted from a Ruby file with invalid bytes" do
    Dir.mktmpdir do |dir|
      File.binwrite("#{dir}/post.rb", "# TODO: améliorer \xFF ici\n".b)
      annotation = Rails::SourceAnnotationExtractor.new("TODO").find_in(dir)["#{dir}/post.rb"].first

      if defined?(Prism)
        assert_equal Encoding::UTF_8, annotation.text.encoding
        assert_equal "améliorer � ici", annotation.text
      else
        assert_equal Encoding::BINARY, annotation.text.encoding
        assert_equal "améliorer \xFF ici".b, annotation.text
      end
    end
  end
end
