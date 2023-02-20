# frozen_string_literal: true

require "active_support/core_ext/hash/except"
require "active_support/core_ext/hash/keys"
require "active_support/core_ext/array/extract_options"
require "active_support/core_ext/module/introspection"
require "active_support/core_ext/module/redefine_method"
require "active_support/inflector"
require "active_support/core_ext/hash/indifferent_access"

module ActiveModel
  module NestedAttributes
    extend ActiveSupport::Concern

    class TooManyModels < ArgumentError
    end

    # Raised when the `id` in a one-to-one attributes hash does not match the
    # `id` of the assigned model.
    class ModelNotFound < ArgumentError
    end

    included do
      class_attribute :nested_attributes_options, instance_writer: false, default: {}
    end

    # Active Model Nested \Attributes
    # ===============================
    #
    # Nested attributes allow you to write attributes on associated models
    # through the parent. By default nested attribute writing is turned off
    # and you can enable it using the accepts_nested_attributes_for class
    # method. When you enable nested attributes an attribute writer is
    # defined on the model.
    #
    # The attribute writer is named after the association, which means that
    # in the following example, two new methods are added to your model:
    #
    # `author_attributes=(attributes)` and
    # `pages_attributes=(attributes)`.
    #
    # ```
    # class Book
    #   include ActiveModel::Model
    #   include ActiveModel::NestedAttributes
    #
    #   attr_accessor :author
    #   attr_accessor :pages
    #
    #   accepts_nested_attributes_for :author, class_name: "Author"
    #   accepts_nested_attributes_for :pages, class_name: "Page"
    # end
    # ```
    #
    # ### One-to-one
    #
    # Consider a Member model that has an `:avatar` attribute:
    #
    # ```
    # class Member
    #   include ActiveModel::Model
    #   include ActiveModel::NestedAttributes
    #
    #   attr_accessor :avatar
    #   accepts_nested_attributes_for :avatar, class_name: "Avatar"
    # end
    # ```
    #
    # Enabling nested attributes on a one-to-one association allows you to
    # create the member and avatar in one go:
    #
    # ```
    # params = { member: { name: "Jack", avatar_attributes: { icon: "smiling" } } }
    # member = Member.new(params[:member])
    # member.name # => "Jack"
    # member.avatar.icon # => "smiling"
    # ```
    #
    # It also allows you to write to the avatar through the member:
    #
    # ```
    # params = { member: { avatar_attributes: { id: "2", icon: "sad" } } }
    # member.assign_attributes params[:member]
    # member.avatar.icon # => "sad"
    # ```
    #
    # When the attributes hash includes an `id`, it must match the `id` of the
    # assigned model. Otherwise, assignment raises
    # ActiveModel::NestedAttributes::ModelNotFound. The `id` of an assigned model
    # is never overwritten.
    #
    # Note When defining nested attributes defined through `attr_accessor` or
    # `attr_writer`, Active Model will infer a one-to-one relationship for
    # singular attribute names. To force a one-to-one relationship, pass
    # `array: false`:
    #
    # ```
    # class Shepherd
    #   include ActiveModel::Model
    #   include ActiveModel::NestedAttributes
    #
    #   attr_accessor :sheep
    #   accepts_nested_attributes_for :sheep, array: false, class_name: "Sheep"
    # end
    # ```
    #
    # If you omit the `:class_name` option, the class is responsible
    # for defining a method to build instances from the attributes. In the
    # case of this example, the Member class must define a
    # `build_avatar` method:
    #
    # ```
    # class Member
    #   include ActiveModel::Model
    #   include ActiveModel::NestedAttributes
    #
    #   attr_accessor :avatar
    #   accepts_nested_attributes_for :avatar
    #
    #   def build_avatar(attributes)
    #     Avatar.new(attributes)
    #   end
    # end
    # ```
    #
    # Note that the presence of a `build_`-prefixed method will have
    # precedent over a `:class_name` option when both are available.
    #
    # By default you will only be able to set attributes on the
    # associated model. If you want to destroy the associated model through the
    # attributes hash, you have to enable it first using the
    # `:allow_destroy` option.
    #
    # ```
    # class Member
    #   include ActiveModel::Model
    #   include ActiveModel::NestedAttributes
    #
    #   attr_accessor :avatar
    #   accepts_nested_attributes_for :avatar, class_name: "Avatar", allow_destroy: true
    # end
    # ```
    #
    # Now, when you add the `_destroy` key to the attributes hash, with a
    # value that evaluates to `true`, you will unassign the associated model:
    #
    # ```
    # member.avatar_attributes = { _destroy: "1" }
    # member.avatar # => nil
    # ```
    #
    # If you add the `_destroy` key to the attributes hash and the
    # assigned instance responds to `mark_for_destruction`, assignment
    # will call that method on the associated model:
    #
    # ```
    # member.avatar_attributes = { _destroy: "1" }
    # member.avatar.marked_for_destruction? # => true
    # ```
    #
    # Note that the model will _not_ be unassigned automatically. It is the
    # parent's responsibility to remove models marked for destruction.
    #
    # You may also set a `:reject_if` proc to silently ignore any new record
    # hashes if they fail to pass your criteria. For example, the previous
    # example could be rewritten as:
    #
    # ```
    # class Member
    #   include ActiveModel::Model
    #   include ActiveModel::NestedAttributes
    #
    #   attr_accessor :avatar
    #   accepts_nested_attributes_for :avatar, class_name: "Avatar",
    #     reject_if: proc { |attributes| attributes["icon"].blank? }
    # end
    #
    # params = { member: { name: "joe", avatar_attributes: { icon: "" } } }
    #
    # member = Member.new(params[:member])
    # member.avatar # => nil
    # ```
    #
    # Alternatively, `:reject_if` also accepts a symbol for using methods:
    #
    # ```
    # class Member
    #   include ActiveModel::Model
    #   include ActiveModel::NestedAttributes
    #
    #   attr_accessor :avatar
    #   accepts_nested_attributes_for :avatar, class_name: "Avatar",
    #     reject_if: :reject_avatar
    #
    #   def reject_avatar(attributes)
    #     attributes["icon"].blank?
    #   end
    # end
    # ```
    #
    # ### One-to-many
    #
    # Consider a member that has a number of posts:
    #
    # ```
    # class Member
    #   include ActiveModel::Model
    #   include ActiveModel::NestedAttributes
    #
    #   attr_accessor :posts
    #   accepts_nested_attributes_for :posts, class_name: "Post"
    # end
    # ```
    #
    # You can now set attributes on the associated posts through
    # an attribute hash for a member: include the key `:posts_attributes`
    # with an array of hashes of post attributes as a value.
    #
    # For each hash without an `id` a new model will be instantiated, unless
    # the hash also contains a `_destroy` key that evaluates to `true`.
    #
    # ```
    # params = { member: {
    #   name: "joe", posts_attributes: [
    #     { title: "Kari, the awesome Ruby documentation browser!" },
    #     { title: "The egalitarian assumption of the modern citizen" },
    #     { title: "", _destroy: "1" } # this will be ignored
    #   ]
    # }}
    #
    # member = Member.new(params[:member])
    # member.posts.length # => 2
    # member.posts.first.title # => "Kari, the awesome Ruby documentation browser!"
    # member.posts.second.title # => "The egalitarian assumption of the modern citizen"
    # ```
    #
    # Assignment merges into the collection. A hash with an `id` that matches a
    # model in the collection will update that model, any other hash will add a
    # new model, and models that are not mentioned are retained:
    #
    # ```
    # member.posts.map(&:id) # => [1, 2]
    # member.posts_attributes = [{ id: "1", title: "Updated" }, { title: "New" }]
    # member.posts.map(&:id) # => [1, 2, nil]
    # member.posts.first.title # => "Updated"
    # ```
    #
    # You may also set a `:reject_if` proc to silently ignore any new model
    # hashes if they fail to pass your criteria. For example, the previous
    # example could be rewritten as:
    #
    # ```
    # class Member
    #   include ActiveModel::Model
    #   include ActiveModel::NestedAttributes
    #
    #   attr_accessor :posts
    #   accepts_nested_attributes_for :posts, class_name: "Post",
    #     reject_if: proc { |attributes| attributes["title"].blank? }
    # end
    #
    # params = { member: {
    #   name: "joe", posts_attributes: [
    #     { title: "Kari, the awesome Ruby documentation browser!" },
    #     { title: "The egalitarian assumption of the modern citizen" },
    #     { title: "" } # this will be ignored because of the :reject_if proc
    #   ]
    # }}
    #
    # member = Member.new(params[:member])
    # member.posts.length # => 2
    # member.posts.first.title # => "Kari, the awesome Ruby documentation browser!"
    # member.posts.second.title # => "The egalitarian assumption of the modern citizen"
    # ```
    #
    # Alternatively, `:reject_if` also accepts a symbol for using methods:
    #
    # ```
    # class Member
    #   include ActiveModel::Model
    #   include ActiveModel::NestedAttributes
    #
    #   attr_accessor :posts
    #   accepts_nested_attributes_for :posts, reject_if: :reject_posts
    #
    #   def reject_posts(attributes)
    #     attributes["title"].blank?
    #   end
    # end
    # ```
    #
    # By default the associated models are protected from being destroyed. If
    # you want to destroy any of the associated models through the attributes
    # hash, you have to enable it first using the `:allow_destroy`
    # option. This will allow you to also use the `_destroy` key, along with an
    # `id`, to mark models for destruction:
    #
    # ```
    # class Member
    #   include ActiveModel::Model
    #   include ActiveModel::NestedAttributes
    #
    #   attr_accessor :posts
    #   accepts_nested_attributes_for :posts, class_name: "Post", allow_destroy: true
    # end
    #
    # params = { member: {
    #   posts_attributes: [{ id: "2", _destroy: "1" }]
    # }}
    #
    # member.attributes = params[:member]
    # member.posts.length # => 1
    # member.posts.first.marked_for_destruction? # => true
    # ```
    #
    # When the collection includes a model with a matching `id`, assignment will
    # call `mark_for_destruction` on that instance. Otherwise, it will build an
    # instance from the attributes and mark it. Hashes without an `id` are
    # ignored, and models that do not respond to `mark_for_destruction` are
    # omitted from the collection.
    #
    # Note that the marked models will _not_ be removed automatically. It is the
    # parent's responsibility to remove models marked for destruction.
    #
    # Nested attributes for an associated collection can also be passed in
    # the form of a hash of hashes instead of an array of hashes:
    #
    # ```
    # Member.new(
    #   name: "joe",
    #   posts_attributes: {
    #     first:  { title: "Foo" },
    #     second: { title: "Bar" }
    #   }
    # )
    # ```
    #
    # has the same effect as
    #
    # ```
    # Member.new(
    #   name: "joe",
    #   posts_attributes: [
    #     { title: "Foo" },
    #     { title: "Bar" }
    #   ]
    # )
    # ```
    #
    # The keys of the hash which is the value for `:posts_attributes` are
    # ignored in this case.
    #
    # Passing attributes for an associated collection in the form of a hash
    # of hashes can be used with hashes generated from HTTP/HTML parameters,
    # where there may be no natural way to submit an array of hashes.
    #
    # ### Integration with ActiveModel::Attributes
    #
    # When attributes are declared with the `.attribute` class method provided
    # by the Attributes module, support
    # for nested attributes will construct instances using available
    # Type information. For example, the `accepts_nested_attributes_for`
    # declarations in the following code sample will use the Type that corresponds
    # to `:user` when assigning to `author_attributes` and the Type that
    # correpsonds to `:tags` when assigning to `tags_attributes`:
    #
    # ```
    # class Article
    #   include ActiveModel::Model
    #   include ActiveModel::Attributes
    #   include ActiveModel::NestedAttributes
    #
    #   attribute :author, :user
    #   attribute :tags, :tag
    #
    #   accepts_nested_attributes_for :author
    #   accepts_nested_attributes_for :tags
    # end
    #
    # article = Article.new(
    #   author_attributes: { name: "Pseudo Nym" },
    #   tags_attributes: {
    #     "0" => { name: "actionpack" },
    #     "1" => { name: "actionview" },
    #   }
    # )
    # article.author.class # => User
    # article.tags.map(&:class) # => [Tag, Tag]
    # ```
    #
    # ### Creating forms with nested attributes
    #
    # Use ActionView::Helpers::FormHelper#fields_for to create form elements for
    # nested attributes.
    #
    # Integration test params should reflect the structure of the form. For
    # example:
    #
    # ```
    # post members_path, params: {
    #   member: {
    #     name: "joe",
    #     posts_attributes: {
    #       "0" => { title: "Foo" },
    #       "1" => { title: "Bar" }
    #     }
    #   }
    # }
    # ```
    module ClassMethods
      REJECT_ALL_BLANK_PROC = ActiveSupport::Ractors.shareable_proc { |attributes| attributes.all? { |key, value| key == "_destroy" || value.blank? } }

      # Defines an attributes writer for the specified model(s).
      #
      # Supported options:
      #
      # :allow_destroy
      # :   If true, destroys any members from the attributes hash with a
      # `_destroy` key and a value that evaluates to `true` (e.g. 1,
      # "1", true, or "true"). If the model responds to
      # `mark_for_destruction`, assignment will call that method and the
      # model will remain assigned. Otherwise, it will be omitted from a
      # collection or assigned to `nil`. Members of a collection must be
      # identified by an `id`. This option is `false` by default.
      #
      # :reject_if
      # :   Allows you to specify a Proc or a Symbol pointing to a method
      # that checks whether a model should be built for a certain attribute
      # hash. The hash is passed to the supplied Proc or the method
      # and it should return either `true` or `false`. When no `:reject_if`
      # is specified, a model will be built for all attribute hashes that
      # do not have a `_destroy` value that evaluates to true.
      # Passing `:all_blank` instead of a Proc will create a proc
      # that will reject a model where all the attributes are blank excluding
      # any value for `_destroy`.
      #
      # :limit
      # :   Allows you to specify the maximum number of associated model that
      # can be processed with the nested attributes. Limit also can be specified
      # as a Proc or a Symbol pointing to a method that should return a number.
      # If the size of the nested attributes array exceeds the specified limit,
      # NestedAttributes::TooManyModels exception is raised. If omitted, any
      # number of associations can be processed.
      # Note that the `:limit` option is only applicable to one-to-many
      # associations.
      #
      # :class_name
      # :   Instructs the model on how to transform the attributes into an
      # instance or collection of instances. Accepts either the Class or the
      # class name as a String. If this option is omitted, the Class will be
      # inferred from the attribute name. If the singularized attribute name
      # does not correspond to a Class, the model must define a method to
      # build an instance from attributes. For example, a `:post` one-to-one
      # attribute would call a `build_post(attributes)`
      # method. Similarly, a `:posts` one-to-many attribute would also call a
      # `build_post(attributes)` method.
      #
      # :array
      # :   Optional boolean to control the type. When `false`,  the relationship
      # will be one-to-one. When `array: true`, the relationship will be
      # `:has_many` . If omitted, the type will be inferred by whether or not
      # the attribute name is singular or plural.
      #
      # ### Examples:
      #
      # ```
      # # creates avatar_attributes=
      # accepts_nested_attributes_for :avatar, class_name: "Avatar", reject_if: proc { |attributes| attributes["name"].blank? }
      # # creates avatar_attributes=
      # accepts_nested_attributes_for :avatar, class_name: "Avatar", reject_if: :all_blank
      # # creates avatar_attributes= and posts_attributes=
      # accepts_nested_attributes_for :deer, class_name: "Animal", array: true, allow_destroy: true
      # ```
      def accepts_nested_attributes_for(*attr_names)
        options = { allow_destroy: false }
        options.update(attr_names.extract_options!)
        options.assert_valid_keys(*nested_attributes_option_keys)
        options[:reject_if] = REJECT_ALL_BLANK_PROC if options[:reject_if] == :all_blank

        attr_names.each do |association_name|
          type = prepare_nested_attributes_association(association_name, options)
          self.nested_attributes_options = nested_attributes_options.merge(association_name.to_sym => options)
          generate_association_writer(association_name, type)
        end
      end

      private
        def nested_attributes_option_keys
          [:allow_destroy, :reject_if, :limit, :class_name, :array]
        end

        # Returns whether the association is a :collection or :one_to_one.
        def prepare_nested_attributes_association(association_name, options)
          unless method_defined?(:"#{association_name}=")
            raise ArgumentError, "No attribute found for name `#{association_name}`. Has it been defined yet?"
          end

          collection = options[:array]
          collection = association_name.to_s.pluralize == association_name.to_s if collection.nil?
          collection ? :collection : :one_to_one
        end

        def generate_association_writer(association_name, type)
          generated_nested_attributes_methods.module_eval <<-RUBY, __FILE__, __LINE__ + 1
            silence_redefinition_of_method :#{association_name}_attributes=
            def #{association_name}_attributes=(attributes)
              assign_nested_attributes_for_#{type}_association(:#{association_name}, attributes)
            end
          RUBY
        end

        # Keeps the writers in a module so that classes can override them and
        # call super.
        def generated_nested_attributes_methods
          @generated_nested_attributes_methods ||= Module.new.tap { |mod| include mod }
        end
    end

    private
      # Active Record builds on this module. It overrides how existing records are
      # matched, how records are built, how collections are assigned, and which
      # errors are raised. The other rules are shared.
      UNASSIGNABLE_KEYS = %w( id _destroy ).freeze

      def assign_nested_attributes_for_one_to_one_association(association_name, attributes)
        attributes = extract_nested_attributes(association_name, attributes)
        existing_record = send(association_name)

        if assign_to_existing_record?(association_name, existing_record, attributes)
          unless call_reject_if(association_name, attributes)
            assign_to_or_mark_for_destruction(association_name, existing_record, attributes)
          end
        elsif attributes["id"].present?
          raise_nested_attributes_record_not_found!(association_name, attributes["id"])
        elsif !reject_new_record?(association_name, attributes)
          build_one_to_one_record(association_name, existing_record, attributes.except(*UNASSIGNABLE_KEYS))
        end
      end

      def assign_nested_attributes_for_collection_association(association_name, attributes_collection)
        attributes_collection = extract_nested_attributes_collection(association_name, attributes_collection)

        existing_records = Array(send(association_name))
        records = existing_records.dup

        attributes_collection.each do |attributes|
          index = existing_records.index { |record| matching_id?(record, attributes) } if attributes["id"].present?

          if index
            unless call_reject_if(association_name, attributes)
              records[index] = update_collection_record(association_name, existing_records[index], attributes)
            end
          elsif will_be_destroyed?(association_name, attributes)
            records << build_destroyed_collection_record(association_name, attributes) if attributes["id"].present?
          elsif !call_reject_if(association_name, attributes)
            records << build_collection_record(association_name, attributes)
          end
        end

        assign_attributes association_name => records.compact
      end

      def update_collection_record(association_name, record, attributes)
        destroy = will_be_destroyed?(association_name, attributes)

        if record.respond_to?(:assign_attributes)
          record.assign_attributes(attributes.except(*UNASSIGNABLE_KEYS))
        elsif !destroy
          record = build_collection_record(association_name, attributes)
        end

        destroy ? mark_collection_record_for_destruction(record) : record
      end

      def build_collection_record(association_name, attributes)
        build_nested_record(association_name, association_name.to_s.singularize, attributes.except("_destroy"))
      end

      def build_destroyed_collection_record(association_name, attributes)
        record = build_collection_record(association_name, attributes)
        # Attributes with a declared type are not cast until they are assigned.
        record = self.class.type_for_attribute(association_name).cast(record) if record.is_a?(Hash)

        mark_collection_record_for_destruction(record)
      end

      # Returns nil, so that the record is omitted from the collection, when it
      # cannot be marked.
      def mark_collection_record_for_destruction(record)
        if record.respond_to?(:mark_for_destruction)
          record.mark_for_destruction
          record
        end
      end

      def matching_id?(record, attributes)
        record.try(:id).to_s == attributes["id"].to_s
      end

      def extract_nested_attributes(association_name, attributes)
        attributes = attributes.to_h if attributes.respond_to?(:permitted?)

        unless attributes.is_a?(Hash)
          raise ArgumentError, "Hash expected for `#{association_name}` attributes, got #{attributes.class.name}"
        end

        attributes.with_indifferent_access
      end

      def extract_nested_attributes_collection(association_name, attributes_collection)
        if attributes_collection.respond_to?(:permitted?)
          attributes_collection = attributes_collection.to_h
        end

        unless attributes_collection.is_a?(Hash) || attributes_collection.is_a?(Array)
          raise ArgumentError, "Hash or Array expected for `#{association_name}` attributes, got #{attributes_collection.class.name}"
        end

        if attributes_collection.is_a? Hash
          keys = attributes_collection.keys
          attributes_collection = if keys.include?("id") || keys.include?(:id)
            [attributes_collection]
          else
            attributes_collection.values
          end
        end

        check_record_limit!(nested_attributes_options[association_name][:limit], attributes_collection)

        attributes_collection.map do |attributes|
          attributes = attributes.to_h if attributes.respond_to?(:permitted?)
          attributes.with_indifferent_access
        end
      end

      def assign_to_existing_record?(association_name, existing_record, attributes)
        existing_record && (attributes["id"].blank? || matching_id?(existing_record, attributes))
      end

      def assign_to_or_mark_for_destruction(association_name, record, attributes)
        destroy = will_be_destroyed?(association_name, attributes)

        if record.respond_to?(:assign_attributes)
          record.assign_attributes(attributes.except(*UNASSIGNABLE_KEYS))
        elsif !destroy
          attributes = attributes.except("id") if attributes["id"].blank?
          build_one_to_one_record(association_name, record, attributes.except("_destroy"))
        end

        if destroy
          if record.respond_to?(:mark_for_destruction)
            record.mark_for_destruction
          else
            public_send(:"#{association_name}=", nil)
          end
        end
      end

      def build_one_to_one_record(association_name, _existing_record, attributes)
        assign_attributes association_name => build_nested_record(association_name, association_name.to_s, attributes)
      end

      # Returns the attributes themselves when the attribute's declared type is
      # responsible for casting them into a model.
      def build_nested_record(attribute_name, model_name, attributes)
        method = "build_#{model_name}"

        if respond_to?(method)
          public_send(method, attributes)
        elsif (class_name = nested_attributes_options.dig(attribute_name, :class_name))
          model_class =
            case class_name
            when String then resolve_nested_class(class_name) || ActiveSupport::Inflector.constantize(class_name)
            when Class then class_name
            else raise ArgumentError, "Cannot build attribute `#{attribute_name}` with class_name: #{class_name}"
            end

          model_class.new(attributes)
        elsif can_infer_type_from_attribute_definition?(attribute_name)
          attributes
        elsif (model_class = infer_class_from_attribute_name(model_name))
          model_class.new(attributes)
        else
          raise ArgumentError, "Cannot build attribute `#{attribute_name}`. Specify a class_name: option or define `##{method}`"
        end
      end

      # Undeclared and untyped attributes resolve to the default type, which
      # does not cast.
      def can_infer_type_from_attribute_definition?(attribute_name)
        type = self.class.try(:type_for_attribute, attribute_name)
        type.present? && type != Type.default_value
      end

      def infer_class_from_attribute_name(attribute_name)
        resolve_nested_class(attribute_name.classify)
      end

      # Searches the model's own namespaces from the inside out before the top
      # level, like Active Record does for associations.
      def resolve_nested_class(class_name)
        return class_name.safe_constantize if class_name.start_with?("::")

        [self.class, *self.class.module_parents].each do |namespace|
          next unless namespace.name

          candidate = namespace == Object ? class_name : "#{namespace.name}::#{class_name}"
          constant = candidate.safe_constantize
          return constant if constant.is_a?(Class) && (constant.name == candidate || namespace == Object)
        end

        nil
      end

      def reject_new_record?(attribute_name, attributes)
        will_be_destroyed?(attribute_name, attributes) || call_reject_if(attribute_name, attributes)
      end

      def will_be_destroyed?(attribute_name, attributes)
        allow_destroy?(attribute_name) && has_destroy_flag?(attributes)
      end

      def allow_destroy?(attribute_name)
        nested_attributes_options.dig(attribute_name, :allow_destroy)
      end

      # Determines if a hash contains a truthy _destroy key.
      def has_destroy_flag?(hash)
        Type::Boolean.new.cast(hash["_destroy"])
      end

      def call_reject_if(attribute_name, attributes)
        return false if will_be_destroyed?(attribute_name, attributes)

        case callback = nested_attributes_options.dig(attribute_name, :reject_if)
        when Symbol
          method(callback).arity == 0 ? send(callback) : send(callback, attributes)
        when Proc
          callback.call(attributes)
        end
      end

      def check_record_limit!(limit, attributes_collection)
        if limit
          limit = \
            case limit
            when Symbol
              send(limit)
            when Proc
              limit.call
            else
              limit
            end

          if limit && attributes_collection.size > limit
            raise_too_many_nested_attributes!(limit, attributes_collection.size)
          end
        end
      end

      def raise_too_many_nested_attributes!(limit, size)
        raise TooManyModels, "Maximum #{limit} models are allowed. Got #{size} models instead."
      end

      def raise_nested_attributes_record_not_found!(association_name, record_id)
        raise ModelNotFound, "Couldn't find `#{association_name}` with ID=#{record_id.inspect} for #{self.class.name}"
      end
  end
end
