# frozen_string_literal: true

module ActiveStorage
  module Transformers
    class NullTransformer < Transformer # :nodoc:
      def transform(file, format:)
        yield file
      end
    end
  end
end
