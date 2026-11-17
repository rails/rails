# frozen_string_literal: true

require "stringio"

module ActiveRecord
  # Active Record Schema Dumper
  # ===========================
  #
  # This class is used to dump the database schema for some connection to some
  # output format (i.e., ActiveRecord::Schema).
  class SchemaDumper # :nodoc:
    private_class_method :new

    # A list of tables which should not be dumped to the schema.
    # Acceptable values are strings and regexps.
    def self.ignore_tables
      ActiveRecord.deprecator.warn(<<~MSG)
        `ActiveRecord::SchemaDumper.ignore_tables` is deprecated and will be removed.
        Use `config.active_record.schema_ignored_tables` instead.
      MSG

      ActiveRecord.schema_ignored_tables
    end

    # Sets a list of tables which should not be dumped to the schema.
    def self.ignore_tables=(tables)
      ActiveRecord.deprecator.warn(<<~MSG)
        `ActiveRecord::SchemaDumper.ignore_tables=` is deprecated and will be removed.
        Use `config.active_record.schema_ignored_tables` instead.
      MSG

      ActiveRecord.schema_ignored_tables = tables
    end

    ##
    # :singleton-method:
    # Specify a custom regular expression matching foreign keys which name
    # should not be dumped to db/schema.rb.
    cattr_accessor :fk_ignore_pattern, default: /^fk_rails_[0-9a-f]{10}$/

    ##
    # :singleton-method:
    # Specify a custom regular expression matching check constraints which name
    # should not be dumped to db/schema.rb.
    cattr_accessor :chk_ignore_pattern, default: /^chk_rails_[0-9a-f]{10}$/

    ##
    # :singleton-method:
    # Specify a custom regular expression matching exclusion constraints which name
    # should not be dumped to db/schema.rb.
    cattr_accessor :excl_ignore_pattern, default: /^excl_rails_[0-9a-f]{10}$/

    ##
    # :singleton-method:
    # Specify a custom regular expression matching unique constraints which name
    # should not be dumped to db/schema.rb.
    cattr_accessor :unique_ignore_pattern, default: /^uniq_rails_[0-9a-f]{10}$/

    ##
    # :singleton-method:
    # Callables run just before the tables are dumped, after schemas,
    # extensions and types. Each is called once per dump with the connection
    # and the output stream, and should write Ruby that is valid inside the
    # +ActiveRecord::Schema.define+ block, such as +execute+ calls:
    #
    #   ActiveRecord::SchemaDumper.before_tables_hooks << ->(connection, stream) do
    #     connection.select_values("SELECT ...").each do |definition|
    #       stream.puts "  execute <<~SQL"
    #       stream.puts definition.indent(4)
    #       stream.puts "  SQL"
    #       stream.puts
    #     end
    #   end
    #
    # Use this for objects that tables depend on, like functions called from
    # column defaults or indexes.
    #
    # Hooks run once for each database dumped. On PostgreSQL they run once
    # rather than per schema in +dump_schemas+, so a hook decides which
    # schemas its queries cover.
    cattr_accessor :before_tables_hooks, default: []

    ##
    # :singleton-method:
    # Callables run just after all tables, foreign keys and virtual tables are
    # dumped. They are called like #before_tables_hooks. Use this for objects
    # that depend on tables, like views and triggers.
    cattr_accessor :after_tables_hooks, default: []

    class << self
      def dump(pool = ActiveRecord::Base.connection_pool, stream = $stdout, config = ActiveRecord::Base)
        pool.with_connection do |connection|
          connection.create_schema_dumper(generate_options(config)).dump(stream)
        end
        stream
      end

      private
        def generate_options(config)
          {
            table_name_prefix: config.table_name_prefix,
            table_name_suffix: config.table_name_suffix
          }
        end
    end

    def dump(stream)
      header(stream)
      schemas(stream)
      extensions(stream)
      types(stream)
      run_hooks(before_tables_hooks, stream)
      tables(stream)
      virtual_tables(stream)
      run_hooks(after_tables_hooks, stream)
      trailer(stream)
      versions(stream) if @dump_schema_migrations
      stream
    end

    private
      attr_accessor :table_name

      def run_hooks(hooks, stream)
        hooks.each { |hook| hook.call(@connection, stream) }
      end

      def initialize(connection, options = {})
        @connection = connection
        @version = connection.pool.migration_context.current_version rescue nil
        @options = options
        @ignore_tables = [
          add_prefix_and_suffix(ActiveRecord::Base.schema_migrations_table_name),
          add_prefix_and_suffix(ActiveRecord::Base.internal_metadata_table_name),
          Array(ActiveRecord.schema_ignored_tables)
        ].flatten
        @dump_schema_migrations = connection.pool.db_config.dump_schema_migrations?
      end

      # turns 20170404131909 into "2017_04_04_131909"
      def formatted_version
        stringified = @version.to_s
        return stringified unless stringified.length == 14
        stringified.insert(4, "_").insert(7, "_").insert(10, "_")
      end

      def define_arglist
        @dump_schema_migrations || @version.nil? ? "" : "(version: #{formatted_version})"
      end

      def header(stream)
        stream.puts <<~HEADER
          # This file is auto-generated from the current state of the database. Instead
          # of editing this file, please use the migrations feature of Active Record to
          # incrementally modify your database, and then regenerate this schema definition.
          #
          # This file is the source Rails uses to define your schema when running `bin/rails
          # db:schema:load`. When creating a new database, `bin/rails db:schema:load` tends to
          # be faster and is potentially less error prone than running all of your
          # migrations from scratch. Old migrations may fail to apply correctly if those
          # migrations use external dependencies or application code.
          #
          # It's strongly recommended that you check this file into your version control system.

          ActiveRecord::Schema[#{ActiveRecord::Migration.current_version}].define#{define_arglist} do
        HEADER
      end

      def trailer(stream)
        stream.puts "end"
      end

      def versions(stream)
        pool = @connection.pool

        versions_in_schema_migrations = pool.migration_context.get_all_versions
        versions_in_db_migrate = pool.migration_context.migrations.map(&:version)
        versions_to_dump = versions_in_schema_migrations & versions_in_db_migrate

        if versions_to_dump.any?
          versions_to_dump.map!(&:to_s)
          versions_to_dump.sort_by!(&ActiveRecord.dump_schema_migrations_sort_by)

          stream.puts
          stream.puts "ActiveRecord::Schema.load_schema_migrations(__FILE__)"
          stream.puts "__END__"
          stream.puts versions_to_dump
        end
      end

      # extensions are only supported by PostgreSQL
      def extensions(stream)
      end

      # (enum) types are only supported by PostgreSQL
      def types(stream)
      end

      # schemas are only supported by PostgreSQL
      def schemas(stream)
      end

      # virtual tables are only supported by SQLite
      def virtual_tables(stream)
      end

      def read_schema_metadata(tables)
        @columns = @connection.columns(tables)
        @table_options = @connection.table_options(tables)
        @primary_keys = @connection.primary_keys(tables)
        @indexes = @connection.indexes(tables)
        @foreign_keys = @connection.foreign_keys(tables) if @connection.supports_foreign_keys?
        @check_constraints = @connection.check_constraints(tables) if @connection.supports_check_constraints?
        @exclusion_constraints = @connection.exclusion_constraints(tables) if @connection.supports_exclusion_constraints?
        @unique_constraints = @connection.unique_constraints(tables) if @connection.supports_unique_constraints?
      end

      def tables(stream)
        sorted_tables = @connection.tables.sort

        not_ignored_tables = sorted_tables.reject { |table_name| ignored?(table_name) }

        read_schema_metadata(not_ignored_tables)

        not_ignored_tables.each_with_index do |table_name, index|
          table(table_name, stream)
          stream.puts if index < not_ignored_tables.count - 1
        end

        # dump foreign keys at the end to make sure all dependent tables exist.
        if @connection.supports_foreign_keys?
          foreign_keys_stream = StringIO.new
          not_ignored_tables.each do |tbl|
            foreign_keys(tbl, foreign_keys_stream)
          end

          foreign_keys_string = foreign_keys_stream.string
          stream.puts if foreign_keys_string.length > 0

          stream.print foreign_keys_string
        end
      end

      def table(table, stream)
        columns = @columns[table]
        begin
          self.table_name = table

          tbl = StringIO.new

          # first dump primary key column
          pk = @primary_keys[table]
          pk = pk.first unless pk.size > 1

          tbl.print "  create_table #{relation_name(remove_prefix_and_suffix(table)).inspect}"

          case pk
          when String
            tbl.print ", primary_key: #{pk.inspect}" unless pk == "id"
            pkcol = columns.detect { |c| c.name == pk }
            pkcolspec = column_spec_for_primary_key(pkcol)
            unless pkcolspec.empty?
              if pkcolspec != pkcolspec.slice(:id, :default)
                pkcolspec = { id: { type: pkcolspec.delete(:id), **pkcolspec }.compact }
              end
              tbl.print ", #{format_colspec(pkcolspec)}"
            end
          when Array
            tbl.print ", primary_key: #{pk.inspect}"
          else
            tbl.print ", id: false"
          end

          table_options = @table_options[table]
          if table_options.present?
            tbl.print ", #{format_options(table_options)}"
          end

          tbl.puts ", force: :cascade do |t|"

          # then dump all non-primary key columns
          columns.each do |column|
            raise StandardError, "Unknown type '#{column.sql_type}' for column '#{column.name}'" unless @connection.valid_type?(column.type)
            next if column.name == pk

            type, colspec = column_spec(column)
            if type.is_a?(Symbol)
              tbl.print "    t.#{type} #{column.name.inspect}"
            else
              tbl.print "    t.column #{column.name.inspect}, #{type.inspect}"
            end
            tbl.print ", #{format_colspec(colspec)}" if colspec.present?
            tbl.puts
          end

          indexes_in_create(table, tbl)
          remaining = check_constraints_in_create(table, tbl) if @connection.supports_check_constraints?
          exclusion_constraints_in_create(table, tbl) if @connection.supports_exclusion_constraints?
          unique_constraints_in_create(table, tbl) if @connection.supports_unique_constraints?

          tbl.puts "  end"

          if remaining
            tbl.puts
            tbl.print remaining.string
          end

          stream.print tbl.string
        rescue => e
          stream.puts "# Could not dump table #{table.inspect} because of following #{e.class}"
          stream.puts "#   #{e.message}"
          stream.puts
        ensure
          self.table_name = nil
        end
      end

      # Keep it for indexing materialized views
      def indexes(table, stream)
        if (indexes = @connection.indexes(table)).any?
          add_index_statements = indexes.map do |index|
            table_name = remove_prefix_and_suffix(index.table)
            "  add_index #{([relation_name(table_name).inspect] + index_parts(index)).join(', ')}"
          end

          stream.puts add_index_statements.sort.join("\n")
          stream.puts
        end
      end

      def indexes_in_create(table, stream)
        if (indexes = @indexes[table]).any?
          if @connection.supports_exclusion_constraints? && (exclusion_constraints = @exclusion_constraints[table]).any?
            exclusion_constraint_names = exclusion_constraints.collect(&:name)

            indexes = indexes.reject { |index| exclusion_constraint_names.include?(index.name) }
          end

          if @connection.supports_unique_constraints? && (unique_constraints = @unique_constraints[table]).any?
            unique_constraint_names = unique_constraints.collect(&:name)

            indexes = indexes.reject { |index| unique_constraint_names.include?(index.name) }
          end

          index_statements = indexes.map do |index|
            "    t.index #{index_parts(index).join(', ')}"
          end
          stream.puts index_statements.sort.join("\n")
        end
      end

      def index_parts(index)
        index_parts = [
          index.columns.inspect,
          "name: #{index.name.inspect}",
        ]
        index_parts << "unique: true" if index.unique
        add_index_column_parts!(index_parts, index)
        index_parts << "where: #{index.where.inspect}" if index.where
        index_parts << "using: #{index.using.inspect}" if !@connection.default_index_type?(index)
        add_index_option_parts!(index_parts, index)
        index_parts
      end

      def add_index_column_parts!(index_parts, index)
        index_parts << "order: #{format_index_parts(index.orders)}" if index.orders.present?
        index_parts
      end

      def add_index_option_parts!(index_parts, index)
        index_parts << "comment: #{index.comment.inspect}" if index.comment
        index_parts
      end

      def check_constraints_in_create(table, stream)
        if (check_constraints = @check_constraints[table]).any?
          check_valid, check_invalid = check_constraints.partition { |chk| chk.validate? }

          unless check_valid.empty?
            check_constraint_statements = check_valid.map do |check|
              "    t.check_constraint #{check_parts(check).join(', ')}"
            end

            stream.puts check_constraint_statements.sort.join("\n")
          end

          unless check_invalid.empty?
            remaining = StringIO.new
            table_name = remove_prefix_and_suffix(table).inspect

            add_check_constraint_statements = check_invalid.map do |check|
              "  add_check_constraint #{([table_name] + check_parts(check)).join(', ')}"
            end

            remaining.puts add_check_constraint_statements.sort.join("\n")
            remaining
          end
        end
      end

      def check_parts(check)
        check_parts = [ check.expression.inspect ]
        check_parts << "name: #{check.name.inspect}" if check.export_name_on_schema_dump?
        check_parts << "validate: #{check.validate?.inspect}" unless check.validate?
        check_parts << "enforced: #{check.enforced?.inspect}" unless check.enforced?
        check_parts
      end

      def foreign_keys(table, stream)
        if (foreign_keys = @foreign_keys[table]).any?
          add_foreign_key_statements = foreign_keys.map do |foreign_key|
            parts = [
              relation_name(remove_prefix_and_suffix(foreign_key.from_table)).inspect,
              relation_name(remove_prefix_and_suffix(foreign_key.to_table)).inspect,
            ]

            if foreign_key.column != @connection.foreign_key_column_for(foreign_key.to_table, "id")
              parts << "column: #{foreign_key.column.inspect}"
            end

            if foreign_key.custom_primary_key?
              parts << "primary_key: #{foreign_key.primary_key.inspect}"
            end

            parts << "name: #{foreign_key.name.inspect}" if foreign_key.export_name_on_schema_dump?
            parts << "on_update: #{foreign_key.on_update.inspect}" if foreign_key.on_update
            parts << "on_delete: #{foreign_key.on_delete.inspect}" if foreign_key.on_delete
            parts << "deferrable: #{foreign_key.deferrable.inspect}" if foreign_key.deferrable
            parts << "validate: #{foreign_key.validate?.inspect}" unless foreign_key.validate?
            parts << "enforced: #{foreign_key.enforced?.inspect}" unless foreign_key.enforced?

            "  add_foreign_key #{parts.join(', ')}"
          end

          stream.puts add_foreign_key_statements.sort.join("\n")
        end
      end

      def format_colspec(colspec)
        colspec.map do |key, value|
          "#{key}: #{ value.is_a?(Hash) ? "{ #{format_colspec(value)} }" : value }"
        end.join(", ")
      end

      def format_options(options)
        options.map { |key, value| "#{key}: #{value.inspect}" }.join(", ")
      end

      def format_index_parts(options)
        if options.is_a?(Hash)
          "{ #{format_options(options)} }"
        else
          options.inspect
        end
      end

      def relation_name(name)
        name
      end

      def remove_prefix_and_suffix(table)
        # This method appears at the top when profiling active_record test cases run.
        # Avoid costly calculation when there are no prefix and suffix.
        return table if @options[:table_name_prefix].blank? && @options[:table_name_suffix].blank?

        prefix = Regexp.escape(@options[:table_name_prefix].to_s)
        suffix = Regexp.escape(@options[:table_name_suffix].to_s)
        table.sub(/\A#{prefix}(.+)#{suffix}\z/, "\\1")
      end

      def add_prefix_and_suffix(table)
        "#{@options[:table_name_prefix]}#{table}#{@options[:table_name_suffix]}"
      end


      def ignored?(table_name)
        @ignore_tables.any? do |ignored|
          ignored === table_name
        end
      end
  end
end
