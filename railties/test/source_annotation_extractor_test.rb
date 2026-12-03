# frozen_string_literal: true

require "abstract_unit"
require "tmpdir"
require "rails/source_annotation_extractor"

class SourceAnnotationExtractorTest < ActiveSupport::TestCase
  test "annotations extracted from a Ruby comment with invalid bytes" do
    Dir.mktmpdir do |dir|
      file = "#{dir}/post.rb"
      File.binwrite(file, "# TODO: améliorer \xFF ici\n".b)
      annotation = Rails::SourceAnnotationExtractor.new("TODO").find_in(dir).fetch(file).first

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
