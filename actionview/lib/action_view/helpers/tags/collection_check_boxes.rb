# frozen_string_literal: true

require "action_view/helpers/tags/collection_helpers"

module ActionView
  module Helpers
    module Tags # :nodoc:
      class CollectionCheckBoxes < Base # :nodoc:
        include CollectionHelpers
        include FormOptionsHelper

        class CheckBoxBuilder < Builder # :nodoc:
          attr_accessor :checked_values

          def checkbox(extra_html_options = {})
            html_options = extra_html_options.merge(@input_html_options)
            html_options[:multiple] = true
            html_options[:skip_default_ids] = false
            if checked_values && !html_options.key?(:checked) && !html_options.key?("checked")
              html_options[:checked] = checked_values.include?(@value)
            end
            @template_object.checkbox(@object_name, @method_name, html_options, @value, nil)
          end
          alias_method :check_box, :checkbox
        end

        def render(&block)
          render_collection_for(CheckBoxBuilder, &block)
        end

        private
          def instantiate_builder(*)
            super.tap { |builder| builder.checked_values = checked_values }
          end

          def checked_values
            return @checked_values if defined?(@checked_values)

            @checked_values =
              if @options[:checked].nil? && (attribute = value).is_a?(Array)
                attribute.to_set
              end
          end

          def render_component(builder)
            builder.checkbox + builder.label
          end

          def hidden_field_name
            "#{super}[]"
          end
      end
    end
  end
end
