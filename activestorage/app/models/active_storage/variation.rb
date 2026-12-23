# frozen_string_literal: true

require "marcel"

# Active Storage \Variation
# =========================
#
# A set of transformations that can be applied to a blob to create a variant. This class is exposed via
# the ActiveStorage::Blob#variant method and should rarely be used directly.
#
# In case you do need to use this directly, it's instantiated using a hash of transformations where
# the key is the command and the value is the arguments. Example:
#
# ```
# ActiveStorage::Variation.new(resize_to_limit: [100, 100], colourspace: "b-w", rotate: "-90", saver: { trim: true })
# ```
#
# The options map directly to [ImageProcessing](https://github.com/janko/image_processing) commands.
class ActiveStorage::Variation
  attr_reader :transformations

  class << self
    # Returns a Variation instance based on the given variator. If the variator is a Variation, it is
    # returned unmodified. If it is a String, it is passed to ActiveStorage::Variation.decode. Otherwise,
    # it is assumed to be a transformations Hash and is passed directly to the constructor.
    def wrap(variator)
      case variator
      when self
        variator
      when String
        decode variator
      else
        new variator
      end
    end

    # Returns a Variation instance with the transformations that were encoded by `encode`.
    def decode(key)
      new ActiveStorage.verifier.verify(key, purpose: :variation)
    end

    # Returns a signed key for the `transformations`, which can be used to refer to a specific
    # variation in a URL or combined key (like `ActiveStorage::Variant#key`).
    def encode(transformations)
      ActiveStorage.verifier.generate(transformations, purpose: :variation)
    end
  end

  #: (Hash[String | Symbol, top]) -> void
  def initialize(transformations)
    @transformations = transformations.deep_symbolize_keys
  end

  def default_to(defaults)
    self.class.new transformations.reverse_merge(defaults)
  end

  # Accepts a File object, performs the `transformations` against it, and
  # saves the transformed image into a temporary file.
  def transform(file, transformer: ActiveStorage.variant_transformer, &block)
    ActiveSupport::Notifications.instrument("transform.active_storage") do
      transformer.new(transformations.except(:format)).transform(file, format: format, &block)
    end
  end

  def format
    transformations.fetch(:format, :png).tap do |format|
      if Marcel::Magic.by_extension(format.to_s).nil?
        raise ArgumentError, "Invalid variant format (#{format.inspect})"
      end
    end
  end

  def content_type
    Marcel::MimeType.for(extension: format.to_s)
  end

  # Returns a signed key for all the `transformations` that this variation was instantiated with.
  #
  #: () -> String
  def key
    self.class.encode(transformations)
  end

  def digest
    # A variation decoded from its signed key went through the JSON message serializer,
    # which turns Symbol values like `format: :webp` into Strings, and Marshal encodes
    # those differently. Digest that same form, so a variation built in memory and one
    # decoded from its key resolve to the same variant.
    normalized = ActiveSupport::JSON.decode(ActiveSupport::JSON.encode(transformations)).deep_symbolize_keys
    OpenSSL::Digest::SHA1.base64digest Marshal.dump(normalized)
  end
end
