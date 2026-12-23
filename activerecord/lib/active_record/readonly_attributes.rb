# frozen_string_literal: true

module ActiveRecord
  class ReadonlyAttributeError < ActiveRecordError
  end

  module ReadonlyAttributes
    extend ActiveSupport::Concern

    included do
      class_attribute :_attr_readonly, instance_accessor: false, default: [].freeze
      class_attribute :_attr_readonly_except, instance_accessor: false
    end

    module ClassMethods
      # Attributes listed as readonly will be used to create a new record.
      # Assigning a new value to a readonly attribute on a persisted record raises an error.
      #
      # By setting `config.active_record.raise_on_assign_to_attr_readonly` to `false`, it will
      # not raise. The value will change in memory, but will not be persisted on `save`.
      #
      # #### Examples
      #
      # ```
      # class Post < ActiveRecord::Base
      #   attr_readonly :title
      # end
      #
      # post = Post.create!(title: "Introducing Ruby on Rails!")
      # post.title = "a different title" # raises ActiveRecord::ReadonlyAttributeError
      # post.update(title: "a different title") # raises ActiveRecord::ReadonlyAttributeError
      # ```
      #
      # Use `:except` to make every column readonly but the given ones, including
      # columns added to the table later. The columns are not read until they are
      # needed, so this doesn't load the schema when the class is defined.
      #
      # ```
      # class Report < ActiveRecord::Base
      #   attr_readonly except: [:status, :published_at]
      # end
      # ```
      #
      # Columns that Active Record maintains itself, which are `updated_at`,
      # `updated_on`, the optimistic locking column and counter caches, are not
      # made readonly by `:except`. Attributes that are not backed by a column are
      # not either.
      #
      # Declarations add up: a column has to be excepted by all the declarations
      # with `:except`, and not be listed as readonly by another, to be writable.
      def attr_readonly(*attributes, except: nil)
        attributes = attributes.map(&:to_s)
        ActiveSupport::ClassAttribute.update(self, :_attr_readonly) do |readonly|
          ActiveSupport::Ractors.make_shareable(readonly | attributes)
        end

        unless except.nil?
          except = Array(except).map(&:to_s)
          ActiveSupport::ClassAttribute.update(self, :_attr_readonly_except) do |current|
            ActiveSupport::Ractors.make_shareable(current ? current & except : except)
          end
        end

        if ActiveRecord._raise_on_assign_to_attr_readonly
          # The code generator changed, also for subclasses that already
          # generated their own writers.
          undefine_attribute_methods
          descendants.each(&:undefine_attribute_methods)
          include(HasReadonlyAttributes)
        end
      end

      # Returns an array of all the attributes that have been specified as readonly.
      def readonly_attributes
        if _attr_readonly_except
          _attr_readonly | column_names.select { |name| readonly_by_exception?(name) }
        else
          _attr_readonly
        end
      end

      def readonly_attribute?(name) # :nodoc:
        _attr_readonly.include?(name) || (!_attr_readonly_except.nil? && readonly_by_exception?(name))
      end

      private
        def readonly_by_exception?(name)
          !_attr_readonly_except.include?(name) &&
            columns_hash.key?(name) &&
            name != locking_column &&
            !counter_cache_column?(name) &&
            !timestamp_attributes_for_update_in_model.include?(name)
        end

        def define_method_attribute=(canonical_name, owner:, as: canonical_name)
          if ActiveRecord._raise_on_assign_to_attr_readonly && readonly_attribute?(canonical_name)
            ActiveModel::AttributeMethods::AttrNames.define_attribute_accessor_method(
              canonical_name, writer: true,
            ) do |temp_method_name, attr_name_expr|
              owner.define_cached_method(temp_method_name, as: "#{as}=", namespace: :active_record_readonly) do |batch|
                batch <<
                  "def #{temp_method_name}(value)" <<
                  "  unless new_record?" <<
                  "    raise ActiveRecord::ReadonlyAttributeError.new(#{attr_name_expr})" <<
                  "  end" <<
                  "  @attributes.write_from_user(#{attr_name_expr}, value)" <<
                  "end"
              end
            end
          else
            super
          end
        end

        def same_attribute_methods_as?(parent, name)
          super && readonly_attribute?(name) == parent.readonly_attribute?(name)
        end
    end

    module HasReadonlyAttributes # :nodoc:
      def write_attribute(attr_name, value)
        if !new_record? && self.class.readonly_attribute?(attr_name.to_s)
          raise ReadonlyAttributeError.new(attr_name)
        end

        super
      end

      def _write_attribute(attr_name, value)
        if !new_record? && self.class.readonly_attribute?(attr_name.to_s)
          raise ReadonlyAttributeError.new(attr_name)
        end

        super
      end
    end
  end
end
