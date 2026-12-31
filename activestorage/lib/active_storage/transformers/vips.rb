# frozen_string_literal: true

# Do not remove or reorder these requires.
#
# active_storage/vips disables libvips's unfuzzed loaders and savers.
#
# The others are what raises LoadError when a gem or libvips is missing, which the engine reports as
# an actionable warning. image_processing 2 asks for the ruby-vips gem even when only libvips is
# missing, so ruby-vips has to be required before it to keep the error that names libvips.
require "active_storage/vips"
require "image_processing"
require "ruby-vips"
require "image_processing/vips"

module ActiveStorage
  module Transformers
    class Vips < ImageProcessingTransformer
      def processor
        ImageProcessing::Vips
      end
    end
  end
end
