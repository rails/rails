# frozen_string_literal: true

require "active_record/connection_adapters/mysql/compatibility_behavior"

module ActiveRecord
  module ConnectionAdapters
    module MySQL
      module SchemaStatements # :nodoc:
        # Returns an array of indexes for the given table.
        def indexes(table_name)
          result = fetch_indexes(Array(table_name).map(&:to_s))
          table_name.is_a?(Array) ? result : result[table_name.to_s]
        end

        def create_index_definition(table_name, name, unique, columns, **options)
          MySQL::IndexDefinition.new(table_name, name, unique, columns, **options)
        end

        def remove_foreign_key(from_table, to_table = nil, **options)
          super(from_table, to_table, **without_restrict_actions(options))
        end

        # Drops the foreign key and the columns in one +ALTER TABLE+ statement,
        # so +algorithm+ and +lock+ apply to all of them, and nothing is dropped
        # when they are invalid or rejected by the server.
        def remove_reference(table_name, ref_name, foreign_key: false, polymorphic: false, **options)
          return super unless foreign_key && use_foreign_keys?

          if_exists = options[:if_exists] == true
          column_options = options.slice(:algorithm, :lock)
          foreign_key_options = without_restrict_actions(reference_foreign_key_options(ref_name, foreign_key))
          foreign_key_if_exists = foreign_key_options.delete(:if_exists) == true || if_exists
          to_table = foreign_key_options[:to_table]

          at = build_alter_table_definition(table_name)

          unless foreign_key_if_exists && !foreign_key_exists?(table_name, to_table, **foreign_key_options.slice(:column, :name))
            at.remove_foreign_key(to_table, **foreign_key_options, **column_options)
          end

          column_names = ["#{ref_name}_id"]
          column_names << "#{ref_name}_type" if polymorphic
          column_names.each do |column_name|
            next if if_exists && !column_exists?(table_name, column_name)
            at.remove_column(column_name, **column_options)
          end

          execute_alter_table(at)
        end
        alias :remove_belongs_to :remove_reference

        def check_constraint_options(table_name, expression, options) # :nodoc:
          if options.key?(:enforced) && !supports_enforced_check_constraints?
            if mariadb?
              raise ArgumentError, "NOT ENFORCED check constraints are not supported by MariaDB"
            else
              raise ArgumentError, "NOT ENFORCED check constraints require MySQL 8.0.16+ (got #{database_version})"
            end
          end

          super
        end

        # A legacy bigint primary key was autoincremented as well, so only an
        # integer one needs the default.
        def inject_legacy_primary_key_default?(type)
          type == :integer
        end

        def update_table_definition(table_name, base)
          MySQL::Table.new(table_name, base)
        end

        def compatibility_behavior_for(migration_class)
          MySQL::CompatibilityBehavior.for(migration_class)
        end

        def create_schema_dumper(options)
          MySQL::SchemaDumper.create(self, options)
        end

        # Maps logical Rails types to MySQL-specific data types.
        def type_to_sql(type, limit: nil, precision: nil, scale: nil, size: limit_to_size(limit, type), unsigned: nil, **)
          sql =
            case type.to_s
            when "integer"
              integer_to_sql(limit)
            when "text"
              type_with_size_to_sql("text", size)
            when "blob"
              type_with_size_to_sql("blob", size)
            when "binary"
              if (0..0xfff) === limit
                "varbinary(#{limit})"
              else
                type_with_size_to_sql("blob", size)
              end
            else
              super
            end

          sql = "#{sql} unsigned" if unsigned && type != :primary_key
          sql
        end

        def table_alias_length
          256 # https://dev.mysql.com/doc/refman/en/identifiers.html
        end

        def schema_creation # :nodoc:
          MySQL::SchemaCreation.new(self)
        end

        private
          # RESTRICT is by default in MySQL.
          def without_restrict_actions(options)
            options = options.dup
            options.delete(:on_update) if options[:on_update] == :restrict
            options.delete(:on_delete) if options[:on_delete] == :restrict
            options
          end

          def fetch_indexes(tables)
            return {} if tables.empty?

            # MariaDB has no EXPRESSION column, and neither it nor MySQL before
            # 8.0.13 reports index visibility the same way, so ask for what the
            # server has.
            optional_columns = +""
            optional_columns << ", expression AS 'Expression'" if supports_expression_index?
            if supports_disabling_indexes?
              optional_columns << (mariadb? ? ", IF(ignored = 'NO', 'YES', 'NO') AS 'Enabled'" : ", is_visible AS 'Enabled'")
            end

            fetch_by_schema(tables) do |schema, group|
              by_name = query_all(<<~SQL).group_by { |row| row["Table"] }
                SELECT table_name AS 'Table',
                       index_name AS 'Key_name',
                       non_unique AS 'Non_unique',
                       column_name AS 'Column_name',
                       collation AS 'Collation',
                       sub_part AS 'Sub_part',
                       LOWER(index_type) AS 'Index_type',
                       index_comment AS 'Index_comment'#{optional_columns}
                FROM information_schema.statistics
                WHERE table_schema = #{schema}
                  AND table_name #{table_name_predicate(group)}
                  AND index_name != 'PRIMARY'
                ORDER BY table_name, index_name, seq_in_index
              SQL

              group.index_with { |table| build_indexes(rows_for(by_name, table)) }
            end
          end

          def build_indexes(rows)
            indexes = []
            current_index = nil
            rows.each do |row|
              if current_index != row["Key_name"]
                current_index = row["Key_name"]

                mysql_index_type = row["Index_type"].to_sym
                case mysql_index_type
                when :fulltext, :spatial
                  index_type = mysql_index_type
                when :btree, :hash
                  index_using = mysql_index_type
                end

                index = [
                  row["Table"],
                  row["Key_name"],
                  row["Non_unique"].to_i == 0,
                  [],
                  lengths: {},
                  orders: {},
                  type: index_type,
                  using: index_using,
                  comment: row["Index_comment"].presence,
                ]

                if supports_disabling_indexes?
                  index[-1][:enabled] = row["Enabled"] == "YES"
                end

                indexes << index
              end

              if expression = row["Expression"]
                expression = expression.gsub("\\'", "'")
                expression = +"(#{expression})" unless expression.start_with?("(")
                indexes.last[-2] << expression
                indexes.last[-1][:expressions] ||= {}
                indexes.last[-1][:expressions][expression] = expression
                indexes.last[-1][:orders][expression] = :desc if row["Collation"] == "D"
              else
                indexes.last[-2] << row["Column_name"]
                indexes.last[-1][:lengths][row["Column_name"]] = row["Sub_part"].to_i if row["Sub_part"]
                indexes.last[-1][:orders][row["Column_name"]] = :desc if row["Collation"] == "D"
              end
            end

            indexes.map do |index|
              options = index.pop

              if expressions = options.delete(:expressions)
                orders = options.delete(:orders)
                lengths = options.delete(:lengths)

                columns = index[-1].to_h { |name|
                  [ name.to_sym, expressions[name] || +quote_column_name(name) ]
                }

                index[-1] = add_options_for_index_columns(
                  columns, order: orders, length: lengths
                ).values.join(", ")
              end
              MySQL::IndexDefinition.new(*index, **options)
            end
          end

          def valid_primary_key_options
            super + [:unsigned, :auto_increment]
          end

          def create_table_definition(name, **options)
            MySQL::TableDefinition.new(self, name, **options)
          end

          def create_alter_table(name)
            MySQL::AlterTable.new create_table_definition(name)
          end

          #: (String, Hash[String, untyped], Array[Hash[String, untyped]], Integer) -> ActiveRecord::ConnectionAdapters::MySQL::Column
          def new_column_from_field(table_name, field, _definitions, slot)
            type_metadata = fetch_type_metadata(field["Type"], field["Extra"])
            default, default_function = field["Default"], nil

            if type_metadata.type == :datetime && /\ACURRENT_TIMESTAMP(?:\([0-6]?\))?\z/i.match?(default)
              default = "#{default} ON UPDATE #{default}" if /on update CURRENT_TIMESTAMP/i.match?(field["Extra"])
              default, default_function = nil, default
            elsif type_metadata.extra == "DEFAULT_GENERATED"
              if mariadb?
                default, default_function = nil, default
              else
                default = "(#{default})" unless default.start_with?("(")
                default = default.gsub("\\'", "'")
                default, default_function = nil, default
              end
            elsif type_metadata.type == :text && default&.start_with?("'")
              # strip and unescape quotes
              default = default[1...-1].gsub("\\'", "'")
            end

            MySQL::Column.new(
              field["Field"],
              lookup_cast_type(type_metadata.sql_type),
              default,
              type_metadata,
              field["Null"] == "YES",
              default_function,
              collation: field["Collation"],
              comment: field["Comment"].presence,
              slot: slot
            )
          end

          def fetch_type_metadata(sql_type, extra = "")
            MySQL::TypeMetadata.new(super(sql_type), extra: extra)
          end

          def extract_foreign_key_action(specifier)
            super unless specifier == "RESTRICT"
          end

          def add_index_length(quoted_columns, **options)
            lengths = options_for_index_columns(options[:length])
            quoted_columns.each do |name, column|
              column << "(#{lengths[name]})" if lengths[name].present?
            end
          end

          def index_definition_options(options)
            index_options = super.merge!(
              lengths: options[:length] || {},
              type: options[:type],
            )
            index_options[:enabled] = options[:enabled] unless options[:enabled].nil?
            index_options
          end

          def valid_index_options
            index_options = super
            index_options << :enabled if supports_disabling_indexes?
            index_options << :lock
            index_options
          end

          def add_options_for_index_columns(quoted_columns, **options)
            quoted_columns = add_index_length(quoted_columns, **options)
            super
          end

          def data_source_sql(name = nil, type: nil)
            scope = quoted_scope(name, type: type)

            sql = +"SELECT table_name FROM information_schema.tables"
            sql << " WHERE table_schema = #{scope[:schema]}"

            if scope[:name]
              sql << " AND table_name = #{scope[:name]}"
              sql << " AND table_name IN (SELECT table_name FROM information_schema.tables WHERE table_schema = #{scope[:schema]})"
            end

            sql << " AND table_type = #{scope[:type]}" if scope[:type]
            sql
          end

          def quoted_scope(name = nil, type: nil)
            schema, name = extract_schema_qualified_name(name)
            scope = {}
            scope[:schema] = schema ? quote(schema) : "database()"
            scope[:name] = quote(name) if name
            scope[:type] = quote(type) if type
            scope
          end

          def table_name_predicate(table_names)
            table_names.one? ? "= #{quoted_table_names(table_names)}" : "IN (#{quoted_table_names(table_names)})"
          end

          def bare_table_name(table)
            unquote_identifier(extract_schema_qualified_name(table).last)
          end

          def extract_schema_qualified_name(string)
            schema, name = string.to_s.scan(/[^`.\s]+|`[^`]*`/)
            schema, name = nil, schema unless name
            [schema, name]
          end

          def type_with_size_to_sql(type, size)
            case size&.to_s
            when nil, "tiny", "medium", "long"
              "#{size}#{type}"
            else
              raise ArgumentError,
                "#{size.inspect} is invalid :size value. Only :tiny, :medium, and :long are allowed."
            end
          end

          def limit_to_size(limit, type)
            case type.to_s
            when "text", "blob", "binary"
              case limit
              when 0..0xff;               "tiny"
              when nil, 0x100..0xffff;    nil
              when 0x10000..0xffffff;     "medium"
              when 0x1000000..0xffffffff; "long"
              else raise ArgumentError, "No #{type} type has byte size #{limit}"
              end
            end
          end

          def integer_to_sql(limit)
            case limit
            when 1; "tinyint"
            when 2; "smallint"
            when 3; "mediumint"
            when nil, 4; "int"
            when 5..8; "bigint"
            else raise ArgumentError, "No integer type has byte size #{limit}. Use a decimal with scale 0 instead."
            end
          end
      end
    end
  end
end
