# frozen_string_literal: true

require "action_view/dependency_tracker"

module ActionView
  class Digestor
    class << self
      # Supported options:
      #
      # * `name`         - Template name
      # * `format`       - Template format
      # * `finder`              - An instance of ActionView::LookupContext
      # * `dependencies` - An array of dependent views
      def digest(name:, format: nil, finder:, dependencies: nil)
        if dependencies.nil? || dependencies.empty?
          cache_key = "#{name}.#{format}"
        else
          dependencies_suffix = dependencies.flatten.tap(&:compact!).join(".")
          cache_key = "#{name}.#{format}.#{dependencies_suffix}"
        end

        # this is a correctly done double-checked locking idiom
        # (Concurrent::Map's lookups have volatile semantics)
        finder.digest_cache[cache_key] || digest_mutex.synchronize do
          finder.digest_cache.fetch(cache_key) do # re-check under lock
            path = TemplatePath.parse(name)
            root = digest_tree(path, finder)
            dependencies.each do |injected_dep|
              root.children << Injected.new(injected_dep, nil, nil)
            end if dependencies
            finder.digest_cache[cache_key] = root.digest(finder)
          end
        end
      end

      def logger
        ActionView::Base.logger || NullLogger
      end

      # Create a dependency tree for template named `name`.
      def tree(name, finder, partial = false, seen = {})
        build_tree(name, finder, partial, seen)
      end

      private
        def digest_tree(path, finder)
          digests = finder.digest_cache
          names = dependency_names(digests, finder.view_paths)
          names.clear if digests.empty?
          skipped = ambiguous = false

          # The first name for an identifier wins. A cached subtree may have
          # reached a template before another reference using a different
          # name (e.g. "comments/comment" and "comments/_comment"). In that
          # case we need the full traversal to preserve the order in a cycle.
          root = build_tree(path.to_s, finder, path.partial?, {}) do |name, identifier, node|
            previous = names[identifier]
            if previous.nil?
              names[identifier] = name
            elsif previous != name
              names[identifier] = :ambiguous
              ambiguous = true
            end

            # A leading slash finds the same template, but gives its relative
            # renders other names. Stop reusing subtrees once one is seen.
            names[:absolute] = true if name.start_with?("/")
            ambiguous ||= names[:absolute]

            # Once the tree will be rebuilt anyway, keep the rest of this pass cheap.
            if !node && previous && (skipped || !ambiguous) && digests[name]
              skipped = true
            else
              false
            end
          end

          skipped && ambiguous ? tree(path.to_s, finder, path.partial?) : root
        ensure
          names.clear unless root
        end

        # Keep only names, and only while the digest cache and view paths
        # are alive. Access is serialized by digest_mutex.
        def dependency_names(digests, view_paths)
          caches = ActiveSupport::Ractors.store_if_absent(:action_view_digest_names) { ActiveSupport::WeakKeyMap.new }
          paths = caches[digests] ||= ActiveSupport::WeakKeyMap.new
          paths[view_paths] ||= {}
        end

        def build_tree(name, finder, partial, seen, &)
          logical_name = name.gsub(%r|/_|, "/")
          interpolated = name.include?("#")

          path = TemplatePath.parse(name)

          if !interpolated && (template = find_template(finder, path.name, [path.prefix], partial, []))
            # Record alternate names even for cycles, but always reuse the
            # first node for this identifier in the current tree. The root
            # (seen.empty?) is always expanded because we are computing its digest.
            node = seen[template.identifier]
            skip = block_given? && !seen.empty? && yield(name, template.identifier, node)
            return node if node

            node = seen[template.identifier] = Node.create(name, logical_name, template, partial)
            return node if skip

            deps = DependencyTracker.find_dependencies(name, template, finder.view_paths)
            deps.uniq { |n| n.gsub(%r|/_|, "/") }.each do |dep_file|
              node.children << build_tree(dep_file, finder, true, seen, &)
            end
            node
          else
            unless interpolated # Dynamic template partial names can never be tracked
              logger.error "  Couldn't find template for digesting: #{name}"
            end

            seen[name] ||= Missing.new(name, logical_name, nil)
          end
        end

        # Digest caches are per-Ractor, so the mutex is too.
        def digest_mutex
          ActiveSupport::Ractors.store_if_absent(:action_view_digest_mutex) { Mutex.new }
        end

        def find_template(finder, name, prefixes, partial, keys)
          finder.disable_cache do
            finder.find(name, prefixes, partial, keys)
          end
        end
    end

    class Node
      attr_reader :name, :logical_name, :template, :children

      def self.create(name, logical_name, template, partial)
        klass = partial ? Partial : Node
        klass.new(name, logical_name, template, [])
      end

      #: (String, String?, ActionView::Template?, ?Array[ActionView::Digestor::Node]) -> void
      def initialize(name, logical_name, template, children = [])
        @name         = name
        @logical_name = logical_name
        @template     = template
        @children     = children
      end

      def digest(finder, stack = [])
        ActiveSupport::Digest.hexdigest("#{template.source}-#{dependency_digest(finder, stack)}")
      end

      def dependency_digest(finder, stack)
        children.map do |node|
          if stack.include?(node)
            false
          else
            finder.digest_cache[node.name] ||= begin
                                                 stack.push node
                                                 node.digest(finder, stack).tap { stack.pop }
                                               end
          end
        end.join("-")
      end

      def to_dep_map(seen = Set.new.compare_by_identity)
        if seen.add?(self)
          children.any? ? { name => children.map { |c| c.to_dep_map(seen) } } : name
        else # the tree has a cycle
          name
        end
      end
    end

    class Partial < Node; end

    class Missing < Node
      def digest(finder, _ = []) "" end
    end

    class Injected < Node
      def digest(finder, _ = []) name end
    end

    class NullLogger
      def self.debug(_); end
      def self.error(_); end
    end
  end
end
