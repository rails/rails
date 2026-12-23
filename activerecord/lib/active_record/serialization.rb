# frozen_string_literal: true

module ActiveRecord # :nodoc:
  # Active Record \Serialization
  # ============================
  module Serialization
    extend ActiveSupport::Concern
    include ActiveModel::Serializers::JSON

    KERNEL_METHOD = ::Kernel.instance_method(:method) # A column can be named "method".
    private_constant :KERNEL_METHOD

    included do
      self.include_root_in_json = false
    end

    private
      def attribute_names_for_serialization
        attribute_names
      end

      # The inheritance column is only serialized if it's in :only.
      def serializable_attribute_names
        names = super
        inheritance_column = self.class.inheritance_column

        if names.include?(inheritance_column) && self.class._has_attribute?(inheritance_column)
          names - [inheritance_column]
        else
          names
        end
      end

      # Only looks the given names up, rather than listing every attribute
      # first, unless the list is customized.
      def serializable_only_attributes(only)
        if KERNEL_METHOD.bind_call(self, :attribute_names_for_serialization).owner == Serialization &&
            KERNEL_METHOD.bind_call(self, :attribute_names).owner == AttributeMethods
          hash = {}
          Array(only).each do |name|
            name = name.to_s
            hash[name] = read_attribute_for_serialization(name) if @attributes.key?(name)
          end
          hash
        else
          super
        end
      end
  end
end
