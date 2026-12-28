# frozen_string_literal: true

require "active_record/connection_adapters/postgresql/explain_pretty_printer"

module ActiveRecord
  module ConnectionAdapters
    module PostgreSQL
      module Explain # :nodoc:
        def explain(arel_or_sql, binds = [], options = [])
          sql, binds = to_sql_and_binds(arel_or_sql, binds)
          clause = build_explain_clause(options)
          # PostgreSQL generates a custom plan when bind values are supplied.
          binds = [] if generic_plan_option?(clause) && database_version >= 16_00_00
          result = select_all("#{clause} #{sql}", "EXPLAIN", binds)
          PostgreSQL::ExplainPrettyPrinter.new.pp(result)
        end

        def build_explain_clause(options = [])
          return "EXPLAIN" if options.empty?

          options = options.flat_map do |option|
            option.is_a?(Hash) ? option.to_a.map { |nested| nested.join(" ") } : option
          end

          "EXPLAIN (#{options.join(", ").upcase})"
        end

        private
          def generic_plan_option?(clause)
            clause.split(/[(),]/).reverse_each do |option|
              name, value = option.split
              next unless name == "GENERIC_PLAN"

              return value.nil? || %w[TRUE ON 1].include?(value.delete(%q['"]))
            end
            false
          end
      end
    end
  end
end
