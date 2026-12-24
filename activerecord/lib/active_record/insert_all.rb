# frozen_string_literal: true

require "active_support/core_ext/enumerable"

module ActiveRecord
  class InsertAll # :nodoc:
    attr_reader :model, :connection, :inserts, :keys
    attr_reader :on_duplicate, :update_only, :returning, :unique_by, :update_sql

    class << self
      def execute(relation, ...)
        relation.model.with_connection do |c|
          new(relation, c, ...).execute
        end.tap { relation.reset }
      end
    end

    def initialize(relation, connection, inserts, on_duplicate:, update_only: nil, returning: nil, unique_by: nil, record_timestamps: nil)
      @relation = relation
      @model, @connection = relation.model, connection
      @inserts = inserts.is_a?(Array) ? inserts : inserts.to_a
      @on_duplicate, @update_only, @returning, @unique_by = on_duplicate, update_only, returning, unique_by
      @record_timestamps = record_timestamps.nil? ? model.record_timestamps : record_timestamps
      @stringified = false

      disallow_raw_sql!(on_duplicate)
      disallow_raw_sql!(returning)

      if @inserts.empty?
        @keys = []
      else
        resolve_sti
        resolve_attribute_aliases
        @keys = (@stringified ? @inserts.first : @inserts.first.stringify_keys).keys
      end

      @scope_attributes = relation.scope_for_create.except(@model.inheritance_column)
      @keys |= @scope_attributes.keys

      @returning = (connection.supports_insert_returning? ? primary_keys : false) if @returning.nil?
      @returning = false if @returning == []

      @unique_by = find_unique_index_for(@unique_by) if @on_duplicate != :raise

      configure_on_duplicate_update_logic
      ensure_valid_options_for_connection!
    end

    def execute
      return ActiveRecord::Result.empty if inserts.empty?

      message = +"#{model.name} "
      message << "Bulk " if inserts.many?
      message << (on_duplicate == :update ? "Upsert" : "Insert")
      connection.exec_insert_all self, message
    end

    def updatable_columns
      @updatable_columns ||= keys - readonly_columns - unique_by_columns
    end

    def primary_keys
      Array(@connection.schema_cache.primary_keys(model.table_name))
    end

    def skip_duplicates?
      on_duplicate == :skip
    end

    def update_duplicates?
      on_duplicate == :update
    end

    MISSING_ATTRIBUTE = Object.new.freeze
    private_constant :MISSING_ATTRIBUTE

    def map_key_with_value
      map_indexed_key_with_value { |_i, key, value| yield key, value }
    end

    def map_indexed_key_with_value(&) # :nodoc:
      timestamps_to_merge = model.all_timestamp_attributes_in_model if record_timestamps?
      timestamps_to_merge = nil if timestamps_to_merge&.empty?
      current_timestamp = connection.high_precision_current_timestamp if timestamps_to_merge
      scope_attributes = @scope_attributes
      has_scope_attributes = !scope_attributes.empty?
      cols = keys_including_timestamps
      sym_cols = @stringified ? nil : cols.map(&:to_sym)
      prefer_symbols = false
      if !@stringified && !@inserts.empty?
        @inserts.first.each_key do |k|
          prefer_symbols = k.is_a?(Symbol)
          break
        end
      end

      if has_scope_attributes || timestamps_to_merge
        defaults = cols.map do |key|
          if has_scope_attributes && scope_attributes.key?(key)
            scope_attributes[key]
          elsif timestamps_to_merge&.include?(key)
            current_timestamp
          else
            MISSING_ATTRIBUTE
          end
        end
        overridden = has_scope_attributes ? cols.map { |key| scope_attributes.key?(key) } : nil
      end

      inserts.map do |attributes|
        if @stringified
          map_stringified_row(attributes, cols, defaults, overridden, timestamps_to_merge, &)
        elsif attributes.instance_of?(Hash)
          matched = 0
          fallback = false
          i = 0
          row = cols.map do |key|
            if prefer_symbols
              value = attributes.fetch(sym_cols[i], MISSING_ATTRIBUTE)
              value = attributes.fetch(key, MISSING_ATTRIBUTE) if MISSING_ATTRIBUTE.equal?(value)
            else
              value = attributes.fetch(key, MISSING_ATTRIBUTE)
              value = attributes.fetch(sym_cols[i], MISSING_ATTRIBUTE) if MISSING_ATTRIBUTE.equal?(value)
            end

            if MISSING_ATTRIBUTE.equal?(value)
              if defaults && !MISSING_ATTRIBUTE.equal?(default_value = defaults[i])
                value = default_value
              else
                fallback = true
                break
              end
            else
              matched += 1
              value = defaults[i] if overridden && overridden[i]
            end
            idx = i
            i += 1
            yield idx, key, value
          end

          if fallback || matched != attributes.size
            map_stringified_row(attributes.stringify_keys, cols, defaults, overridden, timestamps_to_merge, &)
          else
            row
          end
        else
          map_stringified_row(attributes.stringify_keys, cols, defaults, overridden, timestamps_to_merge, &)
        end
      end
    end

    def record_timestamps?
      @record_timestamps
    end

    # TODO: Consider renaming this method, as it only conditionally extends keys, not always
    def keys_including_timestamps
      @keys_including_timestamps ||= if record_timestamps?
        (keys | model.all_timestamp_attributes_in_model).sort!
      else
        keys.sort!
      end
    end

    def to_sql
      connection.build_insert_sql(ActiveRecord::InsertAll::Builder.new(self))
    end

    private
      def map_stringified_row(attributes, cols, defaults, overridden, timestamps_to_merge)
        matched = 0
        i = 0
        row = cols.map do |key|
          value = attributes.fetch(key, MISSING_ATTRIBUTE)
          if MISSING_ATTRIBUTE.equal?(value)
            if defaults && !MISSING_ATTRIBUTE.equal?(default_value = defaults[i])
              value = default_value
            else
              verify_attributes(attributes, timestamps_to_merge)
            end
          else
            matched += 1
            value = defaults[i] if overridden && overridden[i]
          end
          idx = i
          i += 1
          yield idx, key, value
        end

        verify_attributes(attributes, timestamps_to_merge) if matched != attributes.size
        row
      end

      def has_attribute_aliases?(attributes)
        attributes.each_key do |attribute|
          return true if model.attribute_alias?(attribute)
        end
        false
      end

      def resolve_sti
        return if model.descends_from_active_record?

        sti_type = model.sti_name
        inheritance_col = model.inheritance_column.to_s
        @inserts = @inserts.map do |insert|
          insert.stringify_keys.reverse_merge(inheritance_col => sti_type)
        end
        @stringified = true
      end

      def resolve_attribute_aliases
        return unless has_attribute_aliases?(@inserts.first)

        @inserts = @inserts.map do |insert|
          hash = @stringified ? insert : insert.stringify_keys
          hash.transform_keys { |attribute| resolve_attribute_alias(attribute) }
        end
        @stringified = true

        @update_only = Array(@update_only).map { |attribute| resolve_attribute_alias(attribute) } if @update_only
        @unique_by = Array(@unique_by).map { |attribute| resolve_attribute_alias(attribute) } if @unique_by
      end

      def resolve_attribute_alias(attribute)
        model.attribute_alias(attribute) || attribute
      end

      def configure_on_duplicate_update_logic
        if custom_update_sql_provided? && update_only.present?
          raise ArgumentError, "You can't set :update_only and provide custom update SQL via :on_duplicate at the same time"
        end

        if update_only.present?
          @updatable_columns = Array(update_only).map(&:to_s)
          @on_duplicate = :update
        elsif custom_update_sql_provided?
          @update_sql = on_duplicate
          @on_duplicate = :update
        elsif @on_duplicate == :update && updatable_columns.empty?
          @on_duplicate = :skip
        end
      end

      def custom_update_sql_provided?
        @custom_update_sql_provided ||= Arel.arel_node?(on_duplicate)
      end

      def find_unique_index_for(unique_by)
        if !connection.supports_insert_conflict_target?
          return if unique_by.nil?

          raise ArgumentError, "#{connection.class} does not support :unique_by"
        end

        name_or_columns = unique_by || model.primary_key
        match = Array(name_or_columns).map(&:to_s)
        sorted_match = match.sort

        if index = unique_indexes.find { |i| match.include?(i.name) || Array(i.columns).sort == sorted_match }
          index
        elsif match == primary_keys
          unique_by.nil? ? nil : ActiveRecord::ConnectionAdapters::IndexDefinition.new(model.table_name, "#{model.table_name}_primary_key", true, match)
        else
          raise ArgumentError, "No unique index found for #{name_or_columns}"
        end
      end

      def unique_indexes
        @connection.schema_cache.indexes(model.table_name).select(&:unique)
      end

      def ensure_valid_options_for_connection!
        if returning && !connection.supports_insert_returning?
          raise ArgumentError, "#{connection.class} does not support :returning"
        end

        if skip_duplicates? && !connection.supports_insert_on_duplicate_skip?
          raise ArgumentError, "#{connection.class} does not support skipping duplicates"
        end

        if update_duplicates? && !connection.supports_insert_on_duplicate_update?
          raise ArgumentError, "#{connection.class} does not support upsert"
        end

        if unique_by && !connection.supports_insert_conflict_target?
          raise ArgumentError, "#{connection.class} does not support :unique_by"
        end
      end

      def readonly_columns
        primary_keys + model.readonly_attributes
      end

      def unique_by_columns
        Array(unique_by&.columns)
      end


      def verify_attributes(attributes, timestamps_to_merge = nil)
        keys_to_verify = attributes.keys
        keys_to_verify |= @scope_attributes.keys unless @scope_attributes.empty?
        keys_to_verify |= timestamps_to_merge if timestamps_to_merge
        if keys_including_timestamps != keys_to_verify.sort!
          missing = keys_including_timestamps - keys_to_verify
          extra = keys_to_verify - keys_including_timestamps
          details = []
          details << "missing: #{missing.inspect}" if missing.any?
          details << "extra: #{extra.inspect}" if extra.any?
          raise ArgumentError, "All objects being inserted must have the same keys (#{details.join(", ")})"
        end
      end

      def disallow_raw_sql!(value)
        return if !value.is_a?(String) || Arel.arel_node?(value)

        raise ArgumentError, "Dangerous query method (method whose arguments are used as raw " \
                             "SQL) called: #{value}. " \
                             "Known-safe values can be passed " \
                             "by wrapping them in Arel.sql()."
      end

      class Builder # :nodoc:
        attr_reader :model

        delegate :skip_duplicates?, :update_duplicates?, :keys, :keys_including_timestamps, :record_timestamps?, :primary_keys, to: :insert_all

        def initialize(insert_all)
          @insert_all, @model, @connection = insert_all, insert_all.model, insert_all.connection
        end

        def into
          "INTO #{model.quoted_table_name} (#{columns_list})"
        end

        def values_list
          cols = keys_including_timestamps
          columns = @model.columns_hash
          types = extract_types_for(cols)
          pks = primary_keys

          serialized = types.map(&:serialized?)
          serialize_cast = types.map { |type| type.equal?((type.itself_if_serialize_cast_value_compatible rescue nil)) }
          pk_columns = cols.map { |key| pks.include?(key) }
          pk_defaults = nil

          values_list = insert_all.map_indexed_key_with_value do |i, key, value|
            if Arel::Nodes::SqlLiteral === value
              value
            elsif value.nil? && pk_columns[i]
              pk_defaults ||= {}
              pk_defaults.fetch(i) { pk_defaults[i] = connection.default_insert_value(columns[key]) }
            else
              type = types[i]
              value = type.cast(value) unless serialized[i] && !value.is_a?(String)
              if serialize_cast[i]
                type.serialize_cast_value(value)
              else
                type.serialize(value)
              end
            end
          end

          connection.visitor.compile(Arel::Nodes::ValuesList.new(values_list))
        end

        def returning
          return unless insert_all.returning

          if insert_all.returning.is_a?(String)
            insert_all.returning
          else
            Array(insert_all.returning).map do |attribute|
              if model.attribute_alias?(attribute)
                "#{quote_column(model.attribute_alias(attribute))} AS #{quote_column(attribute)}"
              else
                quote_column(attribute)
              end
            end.join(",")
          end
        end

        def conflict_target
          if index = insert_all.unique_by
            sql = +"(#{format_columns(index.columns)})"
            sql << " WHERE #{index.where}" if index.where
            sql
          elsif update_duplicates?
            "(#{format_columns(insert_all.primary_keys)})"
          end
        end

        def updatable_columns
          quote_columns(insert_all.updatable_columns)
        end

        def touch_model_timestamps_unless(&block)
          return "" unless update_duplicates? && record_timestamps?

          model.timestamp_attributes_for_update_in_model.filter_map do |column_name|
            if touch_timestamp_attribute?(column_name)
              "#{column_name}=(CASE WHEN (#{updatable_columns.map(&block).join(" AND ")}) THEN #{model.quoted_table_name}.#{column_name} ELSE #{connection.high_precision_current_timestamp} END), "
            end
          end.join
        end

        def raw_update_sql
          insert_all.update_sql
        end

        alias raw_update_sql? raw_update_sql

        private
          attr_reader :connection, :insert_all

          def touch_timestamp_attribute?(column_name)
            insert_all.updatable_columns.exclude?(column_name)
          end

          def columns_list
            format_columns(insert_all.keys_including_timestamps)
          end

          def extract_types_for(keys)
            columns = @model.columns_hash

            keys.map do |key|
              raise UnknownAttributeError.new(model.new, key) unless columns.key?(key)
              model.type_for_attribute(key)
            end
          end

          def format_columns(columns)
            columns.respond_to?(:map) ? quote_columns(columns).join(",") : columns
          end

          def quote_columns(columns)
            columns.map { |column| quote_column(column) }
          end

          def quote_column(column)
            connection.quote_column_name(column)
          end
      end
  end
end
