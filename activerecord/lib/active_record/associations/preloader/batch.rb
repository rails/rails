# frozen_string_literal: true

module ActiveRecord
  module Associations
    class Preloader
      class Batch # :nodoc:
        def initialize(preloaders, available_records:)
          @preloaders = preloaders.reject(&:empty?)
          @available_records = available_records.flatten.group_by { |r| r.class.base_class }
        end

        def call
          branches = @preloaders.flat_map(&:branches)
          until branches.empty?
            loaders = branches.flat_map(&:runnable_loaders)

            unless @available_records.empty?
              loaders.each { |loader| loader.associate_records_from_unscoped(@available_records[loader.klass.base_class]) }
            end

            target_loaders = loaders
            # A lone loader has none to wait for.
            if loaders.size > 1 || loaders.any? && branches.any? { |branch| branch.children.any? }
              future_tables = branches.flat_map do |branch|
                branch.future_classes - branch.runnable_loaders.map(&:klass)
              end.map(&:table_name).uniq

              target_loaders = loaders.reject { |l| future_tables.include?(l.table_name)  }
              target_loaders = loaders if target_loaders.empty?
            end

            group_and_load_similar(target_loaders)
            target_loaders.each(&:run)

            finished, in_progress = branches.partition(&:done?)

            branches = in_progress + finished.flat_map(&:children)
          end
        end

        private
          def group_and_load_similar(loaders)
            loaders = loaders.grep_v(ThroughAssociation)

            # Only loaders of the same class can share a query, so when every
            # loader has a class of its own, skip hashing their scopes' values.
            groups = if loaders.uniq(&:klass).size == loaders.size
              loaders.map { |loader| [loader] }
            else
              loaders.group_by { |loader| [loader.loader_query, loader.klass] }.values
            end

            groups.each do |similar_loaders|
              similar_loaders.first.loader_query.load_records_in_batch(similar_loaders)
            end
          end
      end
    end
  end
end
