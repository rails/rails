# frozen_string_literal: true

module ActiveRecord
  module Encryption
    # An ActiveModel::Type::Value that encrypts/decrypts strings of text.
    #
    # This is the central piece that connects the encryption system with `encrypts` declarations in the
    # model classes. Whenever you declare an attribute as encrypted, it configures an `EncryptedAttributeType`
    # for that attribute.
    class EncryptedAttributeType < ::ActiveModel::Type::Value
      include ActiveModel::Type::Helpers::Mutable

      attr_reader :scheme, :cast_type

      delegate :key_provider, :downcase?, :deterministic?, :previous_schemes, :with_context, :fixed?, to: :scheme
      delegate :accessor, :type, :freezable?, :serialized?, :normalized?, :assert_valid_value, to: :cast_type

      # #### Options
      #
      # * `:scheme` - A `Scheme` with the encryption properties for this attribute.
      # * `:cast_type` - A type that will be used to serialize (before encrypting) and deserialize
      #   (after decrypting). ActiveModel::Type::String by default.
      #
      #: (scheme: ActiveRecord::Encryption::Scheme, ?cast_type: ActiveModel::Type::Value | ActiveRecord::Type::Serialized | ActiveModel::Attributes::Normalization::NormalizedValueType, ?previous_type: boolish, ?default: top) -> void
      def initialize(scheme:, cast_type: ActiveModel::Type::String.new, previous_type: false, default: nil)
        super()
        @scheme = scheme
        @cast_type = cast_type
        @previous_type = previous_type
        @default = default
      end

      def cast(value)
        cast_type.cast(value)
      end

      def with_cast_type(cast_type) # :nodoc:
        self.class.new(scheme: scheme, cast_type: cast_type, previous_type: previous_type?, default: @default)
      end

      def value_for_enum_predicate(attribute) # :nodoc:
        cast_type.serialize(attribute.value)
      end

      def force_equality?(value) # :nodoc:
        # Only a serializer declared after +encrypts+ makes a query compare an array as one value.
        serialized? && cast_type.force_equality?(value)
      end

      def deserialize(value)
        cast_type.deserialize decrypt(value)
      end

      def serialize(value)
        if serialize_with_oldest?
          serialize_with_oldest(value)
        else
          serialize_with_current(value)
        end
      end

      def encrypted?(value)
        with_context { encryptor.encrypted? value }
      end

      #: (top, top) -> bool
      def changed_in_place?(raw_old_value, new_value)
        if raw_old_value.nil? || serialized?
          # The cast type may read NULL, which isn't encrypted, as a default. A serializer compares the text it writes,
          # as equal values can differ there, like 1 and 1.0.
          cast_type.changed_in_place?(decrypt(raw_old_value), new_value)
        else
          deserialize(raw_old_value) != new_value
        end
      end

      def previous_types # :nodoc:
        @previous_types ||= {
          support_unencrypted_data? => build_previous_types_for(previous_schemes_including_clean_text),
        }

        @previous_types[support_unencrypted_data?] || build_previous_types_for(previous_schemes_including_clean_text)
      end

      def support_unencrypted_data?
        scheme.support_unencrypted_data? && !previous_type?
      end

      def freeze
        serialize_with_oldest?
        previous_types_without_clean_text
        previous_types
        clean_text_scheme

        super
      end

      private
        def previous_schemes_including_clean_text
          previous_schemes.including((clean_text_scheme if support_unencrypted_data?)).compact
        end

        def previous_types_without_clean_text
          @previous_types_without_clean_text ||= build_previous_types_for(previous_schemes)
        end

        def build_previous_types_for(schemes)
          schemes.collect do |scheme|
            EncryptedAttributeType.new(scheme: scheme, previous_type: true)
          end
        end

        def previous_type?
          @previous_type
        end

        def decrypt_as_text(value)
          with_context do
            unless value.nil?
              if @default && @default == value
                value
              else
                encryptor.decrypt(value, **decryption_options)
              end
            end
          end
        rescue ActiveRecord::Encryption::Errors::Base => error
          if previous_types_without_clean_text.blank?
            handle_deserialize_error(error, value)
          else
            try_to_deserialize_with_previous_encrypted_types(value)
          end
        end

        def decrypt(value)
          text_to_database_type decrypt_as_text(database_type_to_text(value))
        end

        def try_to_deserialize_with_previous_encrypted_types(value)
          previous_types.each.with_index do |type, index|
            break type.deserialize(value)
          rescue ActiveRecord::Encryption::Errors::Base => error
            handle_deserialize_error(error, value) if index == previous_types.length - 1
          end
        end

        def handle_deserialize_error(error, value)
          if error.is_a?(Errors::Decryption) && support_unencrypted_data?
            value
          else
            raise error
          end
        end

        def serialize_with_oldest?
          return @serialize_with_oldest if defined?(@serialize_with_oldest)

          @serialize_with_oldest = fixed? && previous_types_without_clean_text.present?
        end

        def serialize_with_oldest(value)
          previous_types.first.serialize(type_encrypted_with_oldest.serialize(value))
        end

        # Up to Rails 8.1 the oldest scheme skipped the encryption of an earlier +encrypts+, which reads the value as
        # unencrypted data. Skip it to find those rows, but not for binary data: deterministic encryption alone replaces
        # the bytes that aren't UTF-8.
        def type_encrypted_with_oldest
          type = cast_type
          type = type.cast_type while type.is_a?(EncryptedAttributeType) && type.support_unencrypted_data? && !type.cast_type.binary?
          type
        end

        def serialize_with_current(value)
          casted_value = cast_type.serialize(value)
          casted_value = casted_value&.downcase if downcase?
          encrypt(casted_value.to_s) unless casted_value.nil?
        end

        def encrypt_as_text(value)
          with_context do
            if encryptor.binary? && !cast_type.binary?
              raise Errors::Encoding, "Binary encoded data can only be stored in binary columns"
            end

            encryptor.encrypt(value, **encryption_options)
          end
        end

        def encrypt(value)
          text_to_database_type encrypt_as_text(value)
        end

        def encryptor
          ActiveRecord::Encryption.encryptor
        end

        def encryption_options
          { key_provider: key_provider, cipher_options: { deterministic: deterministic? } }.compact
        end

        def decryption_options
          { key_provider: key_provider }.compact
        end

        def clean_text_scheme
          @clean_text_scheme ||= ActiveRecord::Encryption::Scheme.new(downcase: downcase?, encryptor: ActiveRecord::Encryption::NullEncryptor.new)
        end

        def text_to_database_type(value)
          if value && cast_type.binary?
            ActiveModel::Type::Binary::Data.new(value)
          else
            value
          end
        end

        def database_type_to_text(value)
          if value && cast_type.binary?
            # The bytes come straight from the column, so they skip decorators
            # like +serialize+ and +enum+ that map them to another value.
            binary_cast_type = cast_type
            binary_cast_type = binary_cast_type.subtype while binary_cast_type.respond_to?(:subtype)
            binary_cast_type.deserialize(value)
          else
            value
          end
        end
    end
  end
end
