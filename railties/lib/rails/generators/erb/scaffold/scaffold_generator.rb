# frozen_string_literal: true

require "rails/generators/erb"
require "rails/generators/resource_helpers"

module Erb # :nodoc:
  module Generators # :nodoc:
    class ScaffoldGenerator < Base # :nodoc:
      include Rails::Generators::ResourceHelpers

      argument :attributes, type: :array, default: [], banner: "field:type field:type"

      def create_root_folder
        empty_directory File.join("app/views", controller_file_path)
      end

      def copy_view_files
        available_views.each do |view|
          formats.each do |format|
            filename = filename_with_extensions(view, format)
            template filename, File.join("app/views", controller_file_path, filename)
          end
        end

        copy_record_partial
      end

    private
      def copy_record_partial
        partial_directory = record_partial_directory
        shared_partial = partial_directory != controller_file_path

        if shared_partial
          return if behavior == :revoke
          return if record_partial_exists?(partial_directory)
        end

        partial_destination = File.join("app/views", partial_directory, "_#{singular_name}.html.erb")
        template "partial.html.erb", partial_destination
      end

      def record_partial_directory
        model_name = options[:model_name]
        return controller_file_path unless model_name

        model_partial_path = File.join(model_name.tableize, singular_name)
        if ActionView::Base.prefix_partial_path_with_controller_namespace
          model_partial_path = ActionView::AbstractRenderer::ObjectRendering.merge_prefix_into_object_path(controller_file_path, model_partial_path)
        end

        File.dirname(model_partial_path)
      end

      def record_partial_exists?(partial_directory)
        view_paths = [File.join(destination_root, "app/views"), *ActionController::Base.view_paths]
        ActionView::LookupContext.new(view_paths).exists?(singular_name, [partial_directory], true, [], formats: [:html])
      end

      def available_views
        %w(index edit show new _form)
      end
    end
  end
end
