# frozen_string_literal: true

module ActiveRecord
  module ConnectionAdapters
    module PostgreSQL
      class SchemaCreation < SchemaCreation # :nodoc:
        private
          delegate :database_version, :quote, :supports_index_include?, :supports_nulls_not_distinct?, to: :@conn, private: true

          def visit_AddForeignKey(o)
            super.dup.tap do |sql|
              sql << " NOT VALID" unless o.foreign_key.validate?
            end
          end

          def visit_ForeignKeyDefinition(o)
            super.dup.tap do |sql|
              sql << " DEFERRABLE INITIALLY #{o.deferrable.to_s.upcase}" if o.deferrable
              sql << " NOT ENFORCED" unless o.enforced?
            end
          end

          def visit_CheckConstraintDefinition(o)
            super.dup.tap do |sql|
              sql << " NOT ENFORCED" unless o.enforced?
              sql << " NOT VALID" unless o.validate?
            end
          end

          def visit_ValidateConstraint(o)
            "VALIDATE CONSTRAINT #{quote_column_name(o.name)}"
          end

          def visit_ExclusionConstraintDefinition(o)
            sql = ["CONSTRAINT"]
            sql << quote_column_name(o.name)
            sql << "EXCLUDE"
            sql << "USING #{o.using}" if o.using
            sql << "(#{o.expression})"
            sql << "WHERE (#{o.where})" if o.where
            sql << "DEFERRABLE INITIALLY #{o.deferrable.to_s.upcase}" if o.deferrable

            sql.join(" ")
          end

          def visit_UniqueConstraintDefinition(o)
            column_name = Array(o.column).map { |column| quote_column_name(column) }.join(", ")

            sql = ["CONSTRAINT"]
            sql << quote_column_name(o.name)
            sql << "UNIQUE"
            sql << "NULLS NOT DISTINCT" if supports_nulls_not_distinct? && o.nulls_not_distinct

            if o.using_index
              sql << "USING INDEX #{quote_column_name(o.using_index)}"
            else
              sql << "(#{column_name})"
            end

            if o.deferrable
              sql << "DEFERRABLE INITIALLY #{o.deferrable.to_s.upcase}"
            end

            sql.join(" ")
          end

          def visit_AddExclusionConstraint(o)
            "ADD #{accept(o.exclusion_constraint)}"
          end

          def visit_AddUniqueConstraint(o)
            "ADD #{accept(o.unique_constraint)}"
          end

          def visit_ChangeColumnDefinition(o)
            column = o.column
            column.sql_type = type_to_sql(column.type, **column.options)
            quoted_column_name = quote_column_name(o.name)

            change_column_sql = +"ALTER COLUMN #{quoted_column_name} TYPE #{column.sql_type}"

            options = column_options(column)

            if options[:collation]
              change_column_sql << " COLLATE \"#{options[:collation]}\""
            end

            if options[:using]
              change_column_sql << " USING #{options[:using]}"
            elsif options[:cast_as]
              cast_as_type = type_to_sql(options[:cast_as], **options)
              change_column_sql << " USING CAST(#{quoted_column_name} AS #{cast_as_type})"
            end

            if options.key?(:default)
              if options[:default].nil?
                change_column_sql << ", ALTER COLUMN #{quoted_column_name} DROP DEFAULT"
              else
                quoted_default = quote_default_expression_for_column_definition(options[:default], column)
                change_column_sql << ", ALTER COLUMN #{quoted_column_name} SET DEFAULT #{quoted_default}"
              end
            end

            if options.key?(:null)
              change_column_sql << ", ALTER COLUMN #{quoted_column_name} #{options[:null] ? 'DROP' : 'SET'} NOT NULL"
            end

            change_column_sql
          end

          def visit_ChangeColumnDefaultDefinition(o)
            sql = +"ALTER COLUMN #{quote_column_name(o.column.name)} "
            if o.default.nil?
              sql << "DROP DEFAULT"
            else
              sql << "SET DEFAULT #{quote_default_expression(o.default, o.column)}"
            end
          end

          def add_table_constraints!(statements, o)
            super
            statements.concat(o.exclusion_constraints.map { |exc| accept exc })
            statements.concat(o.unique_constraints.map { |uc| accept uc })
          end

          def add_index_options!(sql, index)
            sql << "INCLUDE (#{quoted_include_columns(index.include)})" if supports_index_include? && index.include
            sql << "NULLS NOT DISTINCT" if supports_nulls_not_distinct? && index.nulls_not_distinct
            sql << "WITH (#{quoted_storage_parameters(index.storage_parameters)})" if index.storage_parameters.present?
            super
          end

          def add_column_options!(sql, options)
            if options[:collation]
              sql << " COLLATE \"#{options[:collation]}\""
            end

            if as = options[:as]
              stored = options[:stored]

              if stored != true && database_version < 18_00_00
                raise ArgumentError, <<~MSG
                  PostgreSQL versions before 18 do not support VIRTUAL (not persisted) generated columns.
                  Specify 'stored: true' option for '#{options[:column].name}'
                MSG
              end

              sql << " GENERATED ALWAYS AS (#{as})"
              sql << (stored ? " STORED" : " VIRTUAL")
            end

            sql << " GENERATED BY DEFAULT AS IDENTITY" if options[:identity]
            super
          end

          def quoted_storage_parameters(parameters)
            return parameters if String === parameters

            parameters.map { |name, value| "#{quote_column_name(name)} = #{quote(value.to_s)}" }.join(", ")
          end

          def quoted_include_columns(o)
            String === o ? o : Array(o).map { |c| quote_column_name(c) }.join(", ")
          end

          # Returns any SQL string to go between CREATE and TABLE. May be nil.
          def table_modifier_in_create(o)
            # A table cannot be both TEMPORARY and UNLOGGED, since all TEMPORARY
            # tables are already UNLOGGED.
            if o.temporary
              " TEMPORARY"
            elsif o.unlogged
              " UNLOGGED"
            end
          end
      end
    end
  end
end
