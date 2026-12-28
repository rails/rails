# frozen_string_literal: true

module ActiveRecord
  module ConnectionAdapters
    module PostgreSQL
      module CompatibilityBehavior # :nodoc: all
        extend Migration::CompatibilityBehavior::Resolver

        class V8_1 < Migration::CompatibilityBehavior
          module SerialPrimaryKey
            private
              def serial_primary_key(type, options)
                type = type.to_sym if type.respond_to?(:to_sym)
                return [type, options] if options.key?(:identity)

                case type
                when :primary_key
                  [:bigserial, options.except(:limit, :default, :precision)]
                when :integer, :bigint
                  if options.key?(:default)
                    [type, options]
                  elsif type == :bigint || options[:limit] == 8
                    [:bigserial, options]
                  else
                    [:serial, options]
                  end
                else
                  [type, options]
                end
              end

              def serial_primary_key_column(type, options)
                return [type, options] unless type.to_s == "primary_key" || options[:primary_key]

                type, options = serial_primary_key(type, options)
                [type, options.merge(primary_key: true)]
              end

              def serial_primary_key_reference(options)
                type = options.fetch(:type, :bigint)
                return options unless type.to_s == "primary_key" || options[:primary_key]

                type, options = serial_primary_key(type, options.except(:type))
                options.merge(type: type, primary_key: true)
              end
          end

          module TableDefinition
            include SerialPrimaryKey

            def column(name, type, **options)
              type, options = serial_primary_key_column(type, options)
              super
            end

            def references(*args, **options)
              super(*args, **serial_primary_key_reference(options))
            end
            alias :belongs_to :references
          end

          include SerialPrimaryKey

          PRIMARY_KEY_OPTIONS = [:limit, :default, :precision, :identity].freeze

          def create_table(table_name, **options)
            if id = options.fetch(:id, :primary_key)
              primary_key_options = options.slice(*PRIMARY_KEY_OPTIONS)

              if id.is_a?(Hash)
                type, primary_key_options = serial_primary_key(
                  id.fetch(:type, :primary_key), primary_key_options.merge(id.except(:type))
                )
                options = options.except(*PRIMARY_KEY_OPTIONS).merge(id: primary_key_options.merge(type: type))
              else
                type, primary_key_options = serial_primary_key(id, primary_key_options)
                options = options.except(*PRIMARY_KEY_OPTIONS).merge(primary_key_options, id: type)
              end
            end

            super
          end

          def add_column(table_name, column_name, type, **options)
            type, options = serial_primary_key_column(type, options)
            super
          end

          def add_columns(table_name, *column_names, type:, **options)
            type, options = serial_primary_key_column(type, options)
            super
          end

          def add_reference(table_name, ref_name, **options)
            super(table_name, ref_name, **serial_primary_key_reference(options))
          end
          alias :add_belongs_to :add_reference

          def enable_extension(...)
            ActiveRecord.deprecator.silence { super }
          end

          def disable_extension(...)
            ActiveRecord.deprecator.silence { super }
          end
        end

        class V7_0 < V8_1
          def disable_extension(name, **options)
            options[:force] = :cascade unless options.key?(:force)
            super
          end

          def add_foreign_key(from_table, to_table, **options)
            options[:deferrable] = :immediate if options[:deferrable] == true
            super
          end
        end

        # For Rails <= 6.1, :datetime was aliased to :timestamp on PostgreSQL;
        # from Rails 7 onwards it resolves to whatever
        # `PostgreSQLAdapter.datetime_type` is set to.
        class V6_1 < V7_0
          def add_column(table_name, column_name, type, **options)
            type = :timestamp if type.to_sym == :datetime
            super
          end

          def change_column(table_name, column_name, type, **options)
            type = :timestamp if type.to_sym == :datetime
            super
          end

          module TableDefinition
            def new_column_definition(name, type, **options)
              type = :timestamp if type.to_sym == :datetime
              super
            end
          end
        end

        # Runs change_column with the type only, then applies :default /
        # :null / :comment separately.
        class V5_1 < V6_1
          def change_column(table_name, column_name, type, **options)
            super(table_name, column_name, type, **options.except(:default, :null, :comment))
            table_name = migration.proper_table_name(table_name, migration.table_name_options) unless connection.respond_to?(:revert)
            connection.change_column_default(table_name, column_name, options[:default]) if options.key?(:default)
            connection.change_column_null(table_name, column_name, options[:null], options[:default]) if options.key?(:null)
            connection.change_column_comment(table_name, column_name, options[:comment]) if options.key?(:comment)
          end
        end

        class V5_0 < V5_1
          def create_table(table_name, **options)
            if options[:id] == :uuid && !options.key?(:default)
              options[:default] = "uuid_generate_v4()"
            end
            super
          end
        end
      end
    end
  end
end
