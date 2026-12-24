# frozen_string_literal: true

require "bigdecimal"
require "active_support/core_ext/hash"

module ActiveJob
  # Raised when an exception is raised during job arguments deserialization.
  #
  # Wraps the original exception raised as `cause`.
  class DeserializationError < StandardError
    def initialize # :nodoc:
      super("Error while trying to deserialize arguments: #{$!.message}")
      set_backtrace $!.backtrace
    end

    # Raised when arguments couldn't be deserialized because a record they
    # reference through a Global ID no longer exists, most likely because it
    # was deleted after the job was enqueued.
    #
    # Jobs whose arguments may legitimately reference deleted records can
    # discard this error:
    #
    # ```
    # class SearchIndexingJob < ApplicationJob
    #   discard_on ActiveJob::DeserializationError::RecordNotFound
    # end
    # ```
    #
    # Unlike its parent class, it isn't raised for other errors that may occur
    # while deserializing arguments, such as transient database connectivity
    # failures, where the referenced record may still exist and a retry could
    # succeed.
    class RecordNotFound < DeserializationError
    end
  end

  # Raised when an unsupported argument type is set as a job argument. We
  # currently support String, Integer, Float, NilClass, TrueClass, FalseClass,
  # BigDecimal, Symbol, Date, Time, DateTime, ActiveSupport::TimeWithZone,
  # ActiveSupport::Duration, Hash, ActiveSupport::HashWithIndifferentAccess,
  # Array, Range, Module, Class, or GlobalID::Identification instances, although this can be
  # extended by adding custom serializers.
  # Raised if you set the key for a Hash something else than a string or
  # a symbol. Also raised when trying to serialize an object which can't be
  # identified with a GlobalID - such as an unpersisted Active Record model.
  class SerializationError < ArgumentError; end

  module Arguments
    # The keyword arguments of a job, as the last of its `arguments`: a Hash
    # that `deserialize` tells from a positional Hash, so that the job's
    # `perform` receives it as keywords.
    class KeywordArguments < Hash # :nodoc:
      # `Array#extract_options!` takes it from the end of the arguments, as it
      # does a plain Hash
      def extractable_options?
        true
      end
    end

    extend self
    # Serializes a set of arguments. Intrinsic types that can safely be
    # serialized without mutation are returned as-is. Arrays/Hashes are
    # serialized element by element. All other types are serialized using
    # GlobalID.
    def serialize(arguments)
      arguments.map { |argument| serialize_argument(argument) }
    end

    def serialize_argument(argument) # :nodoc:
      case argument
      when nil, true, false, Integer, Float # Types that can hardly be subclassed
        argument
      when String
        if argument.class == String
          argument
        else
          begin
            Serializers.serialize(argument)
          rescue SerializationError
            argument
          end
        end
      when Symbol
        { Serializers::OBJECT_SERIALIZER_KEY => "ActiveJob::Serializers::SymbolSerializer", "value" => argument.name }
      when GlobalID::Identification
        convert_to_global_id_hash(argument)
      when Array
        argument.map { |arg| serialize_argument(arg) }
      when ActiveSupport::HashWithIndifferentAccess
        serialize_indifferent_hash(argument)
      when Hash
        serialize_hash_with_symbol_keys(argument)
      else
        Serializers.serialize(argument)
      end
    end

    # Deserializes a set of arguments. Intrinsic types that can safely be
    # deserialized without mutation are returned as-is. Arrays/Hashes are
    # deserialized element by element. All other types are deserialized using
    # GlobalID.
    def deserialize(arguments)
      arguments.map { |argument| deserialize_argument(argument) }
    rescue DeserializationError
      raise
    rescue GlobalID::Locator::RecordNotFound
      raise DeserializationError::RecordNotFound
    rescue
      raise DeserializationError
    end

    private
      # :nodoc:
      GLOBALID_KEY = "_aj_globalid"
      # :nodoc:
      SYMBOL_KEYS_KEY = "_aj_symbol_keys"
      # :nodoc:
      # Marks the keyword arguments. The name is from the Ruby 2 keyword
      # arguments flag that used to carry the distinction; it stays for the
      # jobs already serialized with it.
      KEYWORD_ARGUMENTS_KEY = "_aj_ruby2_keywords"
      # :nodoc:
      WITH_INDIFFERENT_ACCESS_KEY = "_aj_hash_with_indifferent_access"

      # :nodoc:
      RESERVED_KEYS = [
        GLOBALID_KEY, GLOBALID_KEY.to_sym,
        SYMBOL_KEYS_KEY, SYMBOL_KEYS_KEY.to_sym,
        KEYWORD_ARGUMENTS_KEY, KEYWORD_ARGUMENTS_KEY.to_sym,
        Serializers::OBJECT_SERIALIZER_KEY, Serializers::OBJECT_SERIALIZER_KEY.to_sym,
        WITH_INDIFFERENT_ACCESS_KEY, WITH_INDIFFERENT_ACCESS_KEY.to_sym,
      ].to_set.freeze
      private_constant :RESERVED_KEYS, :GLOBALID_KEY,
        :SYMBOL_KEYS_KEY, :KEYWORD_ARGUMENTS_KEY, :WITH_INDIFFERENT_ACCESS_KEY

      def deserialize_argument(argument)
        case argument
        when nil, true, false, String, Integer, Float
          argument
        when Array
          if all_global_ids?(argument)
            deserialize_global_ids(argument)
          else
            argument.map { |arg| deserialize_argument(arg) }
          end
        when Hash
          if serialized_global_id?(argument)
            deserialize_global_id argument
          elsif custom_serialized?(argument)
            Serializers.deserialize(argument)
          else
            deserialize_hash(argument)
          end
        else
          raise ArgumentError, "Can only deserialize primitive arguments: #{argument.inspect}"
        end
      end

      def all_global_ids?(argument)
        argument.size > 1 && argument.all? { |arg| serialized_global_id?(arg) }
      end

      def serialized_global_id?(argument)
        Hash === argument && argument.size == 1 && argument.include?(GLOBALID_KEY)
      end

      def deserialize_global_id(hash)
        GlobalID::Locator.fetch hash[GLOBALID_KEY]
      end

      def deserialize_global_ids(hashes)
        gids = hashes.map { |hash| GlobalID.parse(hash[GLOBALID_KEY]) }

        if locatable_together?(gids)
          records = locate_global_ids(gids)

          if records.size != gids.size || records.include?(nil)
            raise GlobalID::Locator::RecordNotFound, "Couldn't find all records for #{gids.join(", ")}"
          end

          records
        else
          gids.map { |gid| gid && GlobalID::Locator.fetch(gid) }
        end
      end

      def locate_global_ids(gids)
        GlobalID::Locator.locate_many(gids, ignore_missing: true)
      rescue => error
        raise GlobalID::Locator::RecordUnavailable, "Couldn't fetch records for #{gids.join(", ")}: #{error.message}"
      end

      def locatable_together?(gids)
        gids.all? && gids.map(&:app).uniq.one?
      end

      def custom_serialized?(hash)
        hash.key?(Serializers::OBJECT_SERIALIZER_KEY)
      end

      def serialize_hash(argument)
        hash = {}
        argument.each do |key, value|
          hash[serialize_hash_key(key)] = serialize_argument(value)
        end
        hash
      end

      def serialize_hash_with_symbol_keys(argument)
        symbol_keys = []
        hash = {}
        argument.each do |key, value|
          case key
          when RESERVED_KEYS
            raise SerializationError.new("Can't serialize a Hash with reserved key #{key.inspect}")
          when String
            hash[key] = serialize_argument(value)
          when Symbol
            name = key.name
            symbol_keys << name
            hash[name] = serialize_argument(value)
          else
            raise SerializationError.new("Only string and symbol hash keys may be serialized as job arguments, but #{key.inspect} is a #{key.class}")
          end
        end
        hash[argument.is_a?(KeywordArguments) ? KEYWORD_ARGUMENTS_KEY : SYMBOL_KEYS_KEY] = symbol_keys
        hash
      end

      def deserialize_hash(serialized_hash)
        if (indifferent = serialized_hash[WITH_INDIFFERENT_ACCESS_KEY])
          if indifferent == true
            result = ActiveSupport::HashWithIndifferentAccess.new
            serialized_hash.each do |key, value|
              result[key] = deserialize_argument(value) unless key == WITH_INDIFFERENT_ACCESS_KEY
            end
            return result
          end
        elsif (symbol_keys = serialized_hash[SYMBOL_KEYS_KEY])
          if symbol_keys.is_a?(Array)
            return deserialize_hash_with_symbol_keys(serialized_hash, symbol_keys, SYMBOL_KEYS_KEY, false)
          end
        elsif (symbol_keys = serialized_hash[KEYWORD_ARGUMENTS_KEY])
          if symbol_keys.is_a?(Array)
            return deserialize_hash_with_symbol_keys(serialized_hash, symbol_keys, KEYWORD_ARGUMENTS_KEY, true)
          end
        end

        result = serialized_hash.transform_values { |v| deserialize_argument(v) }
        if result.delete(WITH_INDIFFERENT_ACCESS_KEY)
          result = result.with_indifferent_access
        elsif symbol_keys = result.delete(SYMBOL_KEYS_KEY)
          result = transform_symbol_keys(result, symbol_keys)
        elsif symbol_keys = result.delete(KEYWORD_ARGUMENTS_KEY)
          result = KeywordArguments[transform_symbol_keys(result, symbol_keys)]
        end
        result
      end

      def deserialize_hash_with_symbol_keys(serialized_hash, symbol_keys, meta_key, keyword_arguments)
        if !symbol_keys.empty? && symbol_keys.size == serialized_hash.size - 1
          result = keyword_arguments ? KeywordArguments.new : {}
          all_present = true
          symbol_keys.each do |key|
            if key.is_a?(String) && key != meta_key && serialized_hash.key?(key)
              result[key.to_sym] = deserialize_argument(serialized_hash[key])
            else
              all_present = false
              break
            end
          end
          return result if all_present && result.size == symbol_keys.size
        end

        if symbol_keys.all?(String)
          result = keyword_arguments ? KeywordArguments.new : {}
          if symbol_keys.empty?
            serialized_hash.each do |key, value|
              next if key == meta_key || key == WITH_INDIFFERENT_ACCESS_KEY || (keyword_arguments && key == SYMBOL_KEYS_KEY)
              result[key] = deserialize_argument(value)
            end
            return result
          end

          has_string_key = false
          serialized_hash.each do |key, value|
            next if key == meta_key || key == WITH_INDIFFERENT_ACCESS_KEY || (keyword_arguments && key == SYMBOL_KEYS_KEY)
            if symbol_keys.include?(key)
              result[key.to_sym] = deserialize_argument(value)
            else
              has_string_key = true
              result[key] = deserialize_argument(value)
            end
          end
          if !has_string_key && result.size > 1
            ordered = keyword_arguments ? KeywordArguments.new : {}
            symbol_keys.each do |k|
              sym = k.to_sym
              ordered[sym] = result[sym] if result.key?(sym)
            end
            return ordered
          end
          return result
        end

        result = serialized_hash.transform_values { |v| deserialize_argument(v) }
        result.delete(WITH_INDIFFERENT_ACCESS_KEY)
        result.delete(SYMBOL_KEYS_KEY) if keyword_arguments
        symbol_keys = result.delete(meta_key)
        result = transform_symbol_keys(result, symbol_keys)
        keyword_arguments ? KeywordArguments[result] : result
      end

      def serialize_hash_key(key)
        case key
        when RESERVED_KEYS
          raise SerializationError.new("Can't serialize a Hash with reserved key #{key.inspect}")
        when String
          key
        when Symbol
          key.name
        else
          raise SerializationError.new("Only string and symbol hash keys may be serialized as job arguments, but #{key.inspect} is a #{key.class}")
        end
      end

      def serialize_indifferent_hash(indifferent_hash)
        result = serialize_hash(indifferent_hash)
        result[WITH_INDIFFERENT_ACCESS_KEY] = true
        result
      end

      def transform_symbol_keys(hash, symbol_keys)
        # NOTE: HashWithIndifferentAccess#transform_keys always
        # returns stringified keys with indifferent access
        # so we call #to_h here to ensure keys are symbolized.
        hash = hash.to_h

        # Some queues don't preserve the order of the keys, like the ones that
        # store the arguments in a PostgreSQL jsonb column. symbol_keys is an
        # Array, so it still has the original order.
        hash = hash.slice(*symbol_keys) if (hash.keys - symbol_keys).empty?

        hash.transform_keys do |key|
          if symbol_keys.include?(key)
            key.to_sym
          else
            key
          end
        end
      end

      def convert_to_global_id_hash(argument)
        { GLOBALID_KEY => argument.to_global_id.to_s }
      rescue URI::GID::MissingModelIdError
        raise SerializationError, "Unable to serialize #{argument.class} " \
          "without an id. (Maybe you forgot to call save?)"
      end
  end

  ActiveSupport.run_load_hooks(:active_job_arguments, Arguments)
end
