# frozen_string_literal: true

require "monitor"

module Rails
  class Application
    class RoutesReloader
      include ActiveSupport::Callbacks

      attr_reader :route_sets, :paths, :external_routes
      attr_accessor :eager_load
      attr_writer :run_once_after_load_paths # :nodoc:
      delegate :execute_if_updated, :updated?, to: :updater

      def initialize(file_watcher: ActiveSupport::FileUpdateChecker)
        @paths      = []
        @route_sets = []
        @external_routes = []
        @eager_load = false
        @load_state = nil # nil (not loaded yet) | :loading | :loaded
        @load_lock = Monitor.new
        @file_watcher = file_watcher
      end

      # Returns `true` if the routes are loaded.
      #
      #: () -> bool
      def loaded
        @load_state == :loaded
      end

      def reload!
        @load_lock.synchronize do
          previous_state, @load_state = @load_state, :loading
          clear!
          load_paths
          finalize!
          if eager_load
            route_sets.each(&:eager_load!)
            warn_about_missing_controllers
          end
        ensure
          @load_state = previous_state
          revert
        end
      end

      def execute
        @load_lock.synchronize do
          updater.execute
          @load_state ||= :loaded
        end
      end

      def execute_unless_loaded
        return false if @load_state == :loaded

        @load_lock.synchronize do
          # Another thread finished the load while this one was blocked on
          # @load_lock. Return true so callers like
          # LazyRouteSet#method_missing retry the url helper that was
          # missing when they were called.
          return true if @load_state == :loaded

          # Drawing the routes re-enters this method on the same thread —
          # config/routes.rb itself calls routes.draw — through the
          # reentrant Monitor; without this check the nested call would
          # recurse into another draw.
          return false if @load_state == :loading

          # Hold :loading across after_routes_loaded as well. reload! restores
          # the previous state when it finishes, so if we left that as nil a
          # hook that touched routes would re-enter and draw again.
          @load_state = :loading

          # reload! sets disable_clear_and_finalize back to false on every
          # route set. A caller that set it before triggering this load, to
          # draw on top of the loaded routes, would otherwise lose it and
          # clear them.
          drawing_on_top = route_sets.select(&:disable_clear_and_finalize)
          begin
            execute
            ActiveSupport.run_load_hooks(:after_routes_loaded, Rails.application)
            @load_state = :loaded
            true
          ensure
            @load_state = nil if @load_state == :loading
            drawing_on_top.each do |routes|
              routes.disable_clear_and_finalize = true unless routes.frozen?
            end
          end
        end
      end

    private
      def updater
        @updater ||= begin
          dirs = @external_routes.each_with_object({}) do |dir, hash|
            hash[dir.to_s] = %w(rb)
          end

          @file_watcher.new(paths, dirs) { reload! }
        end
      end

      def clear!
        route_sets.each do |routes|
          routes.disable_clear_and_finalize = true
          routes.clear!
        end
      end

      def load_paths
        paths.each { |path| load(path) }
        run_after_load_paths_callback
      end

      def run_after_load_paths_callback
        if @run_once_after_load_paths
          @run_once_after_load_paths.call
          @run_once_after_load_paths = nil
        end
      end

      def finalize!
        route_sets.each(&:finalize!)
      end

      def warn_about_missing_controllers
        return unless Rails.logger

        route_sets.each do |routes|
          routes.missing_controller_messages.each { |message| Rails.logger.warn(message) }
        end
      end

      def revert
        route_sets.each do |routes|
          next if routes.frozen?

          routes.disable_clear_and_finalize = false
        end
      end
    end
  end
end
