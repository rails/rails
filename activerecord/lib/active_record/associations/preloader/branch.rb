# frozen_string_literal: true

module ActiveRecord
  module Associations
    class Preloader
      class Branch # :nodoc:
        attr_reader :association, :children, :parent
        attr_reader :scope, :associate_by_default
        attr_writer :preloaded_records

        def initialize(association:, children:, parent:, associate_by_default:, scope:)
          @association = if association
            begin
              @association = association.to_sym
            rescue NoMethodError
              raise ArgumentError, "Association names must be Symbol or String, got: #{association.class.name}"
            end
          end
          @parent = parent
          @scope = scope
          @associate_by_default = associate_by_default

          @children = build_children(children)
          @loaders = nil
        end

        def future_classes
          classes = immediate_future_classes
          children.each { |child| classes.concat(child.future_classes) }
          classes.uniq!
          classes
        end

        def immediate_future_classes
          if parent.done?
            loaders.flat_map(&:future_classes).uniq
          else
            likely_reflections.reject(&:polymorphic?).flat_map do |reflection|
              reflection.
                chain.
                map(&:klass)
            end.uniq
          end
        end

        def target_classes
          if done?
            preloaded_records.map(&:klass).uniq
          elsif parent.done?
            loaders.map(&:klass).uniq
          else
            likely_reflections.reject(&:polymorphic?).map(&:klass).uniq
          end
        end

        def likely_reflections
          parent_classes = parent.target_classes
          parent_classes.filter_map do |parent_klass|
            parent_klass._reflect_on_association(@association)
          end
        end

        def root?
          parent.nil?
        end

        def source_records
          @parent.preloaded_records
        end

        def preloaded_records
          @preloaded_records ||= loaders.flat_map(&:preloaded_records)
        end

        def done?
          root? || (@loaders && @loaders.all?(&:run?))
        end

        def runnable_loaders
          loaders.flat_map(&:runnable_loaders).delete_if(&:run?)
        end

        def grouped_records
          h = {}
          polymorphic_parent = !root? && parent.polymorphic?
          record_class = reflection = has_class = group = nil
          source_records.each do |record|
            unless record.class.equal?(record_class)
              record_class = record.class
              reflection = record_class._reflect_on_association(association)
              # Only a polymorphic association can have no class. The others
              # are built by the loaders, so check they're valid here.
              has_class = reflection && !reflection.polymorphic?
              reflection.check_validity! if has_class
              group = nil
            end
            next if polymorphic_parent && !reflection
            next unless has_class || record.association(association).klass

            group ||= h[reflection] ||= []
            group << record
          end
          h
        end

        def preloaders_for_reflection(reflection, reflection_records)
          loader = preloader_for(reflection)
          # An inherited reflection can resolve differently for each owner class,
          # so include the route when grouping those owners into loaders.
          active_record = reflection.active_record
          group_by_route = reflection_records.any? { |record| !record.class.equal?(active_record) }
          if reflection.scope && reflection.scope.arity != 0
            reflection_records.map do |record|
              klass = record.association(association).klass

              # For instance dependent scopes, the scope is potentially
              # different for each record. To allow this we'll group each
              # object separately unless the resulting scopes are equivalent.
              reflection_scope = loader.reflection_scope_for(reflection, klass, record)
              route = loader.association_route_for(reflection, record.class, klass) if group_by_route

              [klass, route, reflection_scope, record]
            end.group_by do |klass, route, reflection_scope, _|
              [
                klass,
                route,
                reflection_scope.table_name,
                reflection_scope.model.connection_specification_name,
                reflection_scope.values_for_queries,
              ]
            end.map do |_preloader_key, values|
              rhs_klass, _, reflection_scope = values.first
              records = values.map { |_, _, _, record| record }
              loader.new(rhs_klass, records, reflection, scope, reflection_scope, associate_by_default)
            end
          elsif group_by_route
            reflection_records.group_by do |record|
              klass = record.association(association).klass
              [klass, loader.association_route_for(reflection, record.class, klass)]
            end.map do |(rhs_klass, _), records|
              loader.new(rhs_klass, records, reflection, scope, nil, associate_by_default)
            end
          elsif reflection.polymorphic?
            reflection_records.group_by do |record|
              record.association(association).klass
            end.map do |rhs_klass, records|
              loader.new(rhs_klass, records, reflection, scope, nil, associate_by_default)
            end
          else
            [loader.new(reflection.klass, reflection_records, reflection, scope, nil, associate_by_default)]
          end
        end

        def polymorphic?
          return false if root?
          return @polymorphic if defined?(@polymorphic)

          @polymorphic = source_records.any? do |record|
            reflection = record.class._reflect_on_association(association)
            reflection && reflection.options[:polymorphic]
          end
        end

        def loaders
          @loaders ||=
            grouped_records.flat_map do |reflection, reflection_records|
              Deprecation.guard(reflection) { "referenced in query to preload records" }
              preloaders_for_reflection(reflection, reflection_records)
            end
        end

        private
          def build_children(children)
            Array.wrap(children).flat_map { |association|
              Array(association).flat_map { |parent, child|
                Branch.new(
                  parent: self,
                  association: parent,
                  children: child,
                  associate_by_default: associate_by_default,
                  scope: scope
                )
              }
            }
          end

          # Returns a class containing the logic needed to load preload the data
          # and attach it to a relation. The class returned implements a `run` method
          # that accepts a preloader.
          def preloader_for(reflection)
            if reflection.options[:through]
              ThroughAssociation
            else
              Association
            end
          end
      end
    end
  end
end
