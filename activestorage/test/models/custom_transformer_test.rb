# frozen_string_literal: true

require "test_helper"
require "database/setup"

class ActiveStorage::CustomTransformerTest < ActiveSupport::TestCase
  class AudioTransformer < ActiveStorage::Transformers::Transformer
    class << self
      attr_accessor :calls

      def accept?(blob)
        blob.content_type.to_s.start_with?("audio/")
      end
    end

    private
      def process(file, format:)
        self.class.calls = (self.class.calls || []) << { transformations: transformations, format: format }
        file
      end
  end

  class OtherAudioTransformer < AudioTransformer
  end

  class ImageTransformer < AudioTransformer
    def self.accept?(blob)
      blob.image?
    end
  end

  class HtmlTransformer < AudioTransformer
    def self.accept?(blob)
      blob.content_type == "text/html"
    end
  end

  class RejectingTransformer < ActiveStorage::Transformers::Transformer
    def self.accept?(blob)
      false
    end

    private
      def process(file, format:)
        raise "should not be called"
      end
  end

  setup do
    @was_transformers = ActiveStorage.transformers
    @was_tracking, ActiveStorage.track_variants = ActiveStorage.track_variants, false
    [ AudioTransformer, OtherAudioTransformer, ImageTransformer ].each { |transformer| transformer.calls = [] }
  end

  teardown do
    ActiveStorage.transformers = @was_transformers
    ActiveStorage.track_variants = @was_tracking
  end

  test "blob is not variable when no registered transformer accepts it" do
    blob = create_file_blob(filename: "audio.mp3", content_type: "audio/mpeg")

    assert_not blob.variable?
    assert_raises ActiveStorage::InvariableError, match: /content_type=audio\/mpeg/ do
      blob.variant(format: :mp3)
    end
  end

  test "blob is variable when a registered transformer accepts it" do
    ActiveStorage.transformers += [ AudioTransformer ]
    blob = create_file_blob(filename: "audio.mp3", content_type: "audio/mpeg")

    assert blob.variable?
    assert_kind_of ActiveStorage::Variant, blob.variant(format: :mp3)
  end

  test "blob is not variable when the registered transformer rejects it" do
    ActiveStorage.transformers += [ RejectingTransformer ]
    blob = create_file_blob(filename: "audio.mp3", content_type: "audio/mpeg")

    assert_not blob.variable?
  end

  test "processing a variant uses the transformer that accepts the blob" do
    ActiveStorage.transformers += [ RejectingTransformer, AudioTransformer ]
    blob = create_file_blob(filename: "audio.mp3", content_type: "audio/mpeg")

    variant = blob.variant(format: :mp3, sample_rate: 44100).processed

    assert_equal 1, AudioTransformer.calls.size
    assert_equal({ sample_rate: 44100 }, AudioTransformer.calls.first[:transformations])
    assert_equal :mp3, AudioTransformer.calls.first[:format]
    assert_equal blob.download, variant.download
  end

  test "the first registered transformer that accepts the blob processes its variants" do
    ActiveStorage.transformers += [ AudioTransformer, OtherAudioTransformer ]
    blob = create_file_blob(filename: "audio.mp3", content_type: "audio/mpeg")

    blob.variant(format: :mp3).processed

    assert_equal 1, AudioTransformer.calls.size
    assert_empty OtherAudioTransformer.calls
  end

  test "a registered transformer takes precedence over the variant processor" do
    ActiveStorage.transformers += [ ImageTransformer ]
    blob = create_file_blob(filename: "racecar.jpg")

    variant = blob.variant(resize_to_limit: [ 100, 100 ]).processed

    assert_equal 1, ImageTransformer.calls.size
    assert_equal blob.download, variant.download
  end

  test "an image stays variable when the variant processor failed to load" do
    was, ActiveStorage.variant_transformer = ActiveStorage.variant_transformer, nil

    assert create_file_blob(filename: "racecar.jpg").variable?
  ensure
    ActiveStorage.variant_transformer = was
  end

  test "transforming without a transformer uses the variant processor" do
    ActiveStorage.transformers += [ ImageTransformer ]
    variation = ActiveStorage::Variation.new(resize_to_limit: [ 100, 100 ], format: :png)

    variation.transform(file_fixture("racecar.jpg").open) do |output|
      assert_not_equal file_fixture("racecar.jpg").binread, output.read
    end
    assert_empty ImageTransformer.calls
  end

  test "variant of a custom media type carries that type's content type" do
    ActiveStorage.transformers += [ AudioTransformer ]
    blob = create_file_blob(filename: "audio.mp3", content_type: "audio/mpeg")

    assert_equal "audio/mpeg", blob.variant(format: :mp3).content_type
  end

  test "variant of a custom media type defaults to the blob's own format" do
    ActiveStorage.transformers += [ AudioTransformer ]
    blob = create_file_blob(filename: "audio.mp3", content_type: "audio/mpeg")

    variant = blob.variant(sample_rate: 44100)

    assert_equal "mp3", variant.variation.format
    assert_equal "audio/mpeg", variant.content_type
  end

  test "untracked variant of a content type served as binary is uploaded and served as a binary attachment" do
    ActiveStorage.transformers += [ HtmlTransformer ]
    blob = create_blob(filename: "page.html", content_type: "text/html")
    variant = blob.variant({})
    binary_attachment = { content_type: "application/octet-stream", disposition: :attachment, filename: variant.filename }

    uploaded_with = served_with = nil
    blob.service.stub(:upload, ->(_key, _io, **options) { uploaded_with = options }) { variant.processed }
    blob.service.stub(:url, ->(_key, **options) { served_with = options }) { variant.url }

    assert_equal binary_attachment, uploaded_with
    assert_equal binary_attachment, served_with.except(:expires_in)
  end

  test "variant of a custom media type with no known extension requires an explicit format" do
    ActiveStorage.transformers += [ AudioTransformer ]
    blob = create_file_blob(filename: "audio.mp3", content_type: "audio/x-unknown", identify: false)

    assert_raises ActiveStorage::InvariableError, match: /content_type=audio\/x-unknown/ do
      blob.variant(sample_rate: 44100)
    end
    assert_equal :ogg, blob.variant(format: :ogg).variation.format
  end

  test "recorded variant of a custom media type is filed under the blob's own format" do
    ActiveStorage.track_variants = true
    ActiveStorage.transformers += [ AudioTransformer ]
    blob = create_file_blob(filename: "audio.mp3", content_type: "audio/mpeg")

    variant = blob.variant(sample_rate: 44100).processed

    assert_equal "audio.mp3", variant.image.filename.to_s
    assert_equal "audio/mpeg", variant.image.content_type
  end

  test "a non-web image is still converted to PNG" do
    ActiveStorage.transformers += [ AudioTransformer ]
    blob = create_file_blob(filename: "racecar.tif", content_type: "image/tiff")

    assert_equal :png, blob.variant(resize_to_limit: [ 100, 100 ]).variation.format
  end

  test "representable? and representation follow variable?" do
    blob = create_file_blob(filename: "audio.mp3", content_type: "audio/mpeg")
    assert_not blob.representable?
    assert_raises ActiveStorage::UnrepresentableError do
      blob.representation(format: :mp3)
    end

    ActiveStorage.transformers += [ AudioTransformer ]

    assert blob.representable?
    assert_kind_of ActiveStorage::Variant, blob.representation(format: :mp3)
  end

  test "a previewable blob is still represented by its preview" do
    ActiveStorage.transformers += [ AudioTransformer ]
    blob = create_file_blob(filename: "video.mp4", content_type: "video/mp4")

    assert_kind_of ActiveStorage::Preview, blob.representation(resize_to_limit: [ 100, 100 ])
  end

  test "images remain variable through the default transformers" do
    blob = create_file_blob(filename: "racecar.jpg")

    assert blob.variable?

    variant = blob.variant(resize_to_limit: [ 100, 100 ]).processed
    image = read_image(variant)
    assert_equal 100, image.width
    assert_equal 67, image.height
  end

  test "images remain governed by variable_content_types" do
    was = ActiveStorage.variable_content_types
    ActiveStorage.variable_content_types = was - [ "image/jpeg" ]

    assert_not create_file_blob(filename: "racecar.jpg").variable?
  ensure
    ActiveStorage.variable_content_types = was
  end

  test "registering a transformer does not make unrelated types variable" do
    ActiveStorage.transformers += [ AudioTransformer ]

    assert_not create_blob(filename: "hello.txt", content_type: "text/plain").variable?
  end
end
