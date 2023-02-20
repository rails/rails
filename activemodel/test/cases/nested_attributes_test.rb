# frozen_string_literal: true

require "cases/helper"

NestedStruct = Struct.new(:name)

class NestedModel
  class Type < ActiveModel::Type::Value
    private
      def cast_value(value)
        case value
        when NestedModel then value
        else NestedModel.new(value)
        end
      end
  end

  class ArrayType < Type
    private
      def cast_value(value)
        case value
        when Array then value.map { |attributes| cast(attributes) }
        else super
        end
      end
  end

  include ActiveModel::Model

  attr_accessor :name

  def attributes
    { "name" => name }
  end
end

module NestedNamespace
  class NestedModel < ::NestedModel
  end

  class Parent
    include ActiveModel::Model
    include ActiveModel::NestedAttributes

    attr_accessor :nested_model, :nested_models, :named_model

    accepts_nested_attributes_for :nested_model, :nested_models
    accepts_nested_attributes_for :named_model, class_name: "NestedModel"
  end
end

class NestedRecord < NestedModel
  def mark_for_destruction
    @marked_for_destruction = true
  end

  def marked_for_destruction?
    @marked_for_destruction
  end

  def _destroy
    marked_for_destruction?
  end
end

module ActiveModel
  class NestedAttributesTest < ActiveModel::TestCase
    test "accepts attributes for one-to-one Active Model" do
      model = model_class do
        attr_accessor :has_one_model

        accepts_nested_attributes_for :has_one_model, class_name: "NestedModel"
      end

      instance = model.new has_one_model_attributes: { name: "Has One" }

      assert_kind_of NestedModel, instance.has_one_model
      assert_equal "Has One", instance.has_one_model.name
      assert_not_predicate instance.has_one_model, :persisted?
    end

    test "accepts attributes for one-to-one Active Model by inferring its class_name: through inflection" do
      model = model_class do
        attr_accessor :nested_model

        accepts_nested_attributes_for :nested_model
      end

      instance = model.new nested_model_attributes: { name: "Has One" }

      assert_kind_of NestedModel, instance.nested_model
      assert_equal "Has One", instance.nested_model.name
      assert_not_predicate instance.nested_model, :persisted?
    end

    test "accepts attributes for one-to-one Active Model by inferring its class_name: through Attribute definition" do
      model = model_class do
        include ActiveModel::Attributes

        attribute :nested_model, NestedModel::Type.new

        accepts_nested_attributes_for :nested_model
      end

      instance = model.new nested_model_attributes: { name: "Has One" }

      assert_kind_of NestedModel, instance.nested_model
      assert_equal "Has One", instance.nested_model.name
      assert_not_predicate instance.nested_model, :persisted?
    end

    test "omits unassignable attributes for one-to-one Active Model inferred through Attribute definition" do
      model = model_class do
        include ActiveModel::Attributes

        attribute :nested_model, NestedModel::Type.new

        accepts_nested_attributes_for :nested_model
      end

      instance = model.new nested_model_attributes: { _destroy: true }

      assert_kind_of NestedModel, instance.nested_model
      assert_not_includes instance.nested_model.attributes.keys, "_destroy"
    end

    test "overrides one-to-one inference when array: false" do
      model = model_class do
        attr_accessor :deer

        accepts_nested_attributes_for :deer, array: false, class_name: "NestedModel"
      end

      instance = model.new deer_attributes: { name: "Has One" }

      assert_kind_of NestedModel, instance.deer
      assert_equal "Has One", instance.deer.name
      assert_not_predicate instance.deer, :persisted?
    end

    test "builds an instance of a one-to-one Active Model from attributes" do
      model = model_class do
        attr_accessor :has_one_model

        accepts_nested_attributes_for :has_one_model

        def build_has_one_model(attributes)
          NestedModel.new(attributes)
        end
      end

      instance = model.new has_one_model_attributes: { name: "Has One" }

      assert_kind_of NestedModel, instance.has_one_model
      assert_equal "Has One", instance.has_one_model.name
      assert_not_predicate instance.has_one_model, :persisted?
    end

    test "gives precedent to the build method over the class_name: option for one-to-one Active Model instances" do
      model = model_class do
        attr_accessor :has_one_model

        accepts_nested_attributes_for :has_one_model, class_name: "NestedModel"

        def build_has_one_model(attributes)
          NestedStruct.new(attributes[:name])
        end
      end

      instance = model.new has_one_model_attributes: { name: "Has One" }

      assert_kind_of NestedStruct, instance.has_one_model
      assert_equal "Has One", instance.has_one_model.name
    end

    test "builds an instance using the reject_if: option" do
      model = model_class do
        attr_accessor :has_one_model

        accepts_nested_attributes_for :has_one_model, class_name: "NestedModel",
          reject_if: -> (attributes) { attributes[:name] == "reject" }
      end

      instance = model.new has_one_model_attributes: { name: "reject" }

      assert_nil instance.has_one_model
    end

    test "accepts_attributes_for one-to-many of Active Models" do
      model = model_class do
        attr_accessor :has_many_models

        accepts_nested_attributes_for :has_many_models, class_name: "NestedModel"
      end

      instance = model.new has_many_models_attributes: { 0 => { name: "Has Many" } }

      instance.has_many_models.each { |model| assert_kind_of NestedModel, model }
      assert_not instance.has_many_models.any?(&:persisted?)
      assert_equal ["Has Many"], instance.has_many_models.map(&:name)
    end

    test "accepts_attributes_for one-to-many of Active Models inferring their class_name: through inflection" do
      model = model_class do
        attr_accessor :nested_models

        accepts_nested_attributes_for :nested_models
      end

      instance = model.new nested_models_attributes: { 0 => { name: "Has Many" } }

      instance.nested_models.each { |model| assert_kind_of NestedModel, model }
      assert_not instance.nested_models.any?(&:persisted?)
      assert_equal ["Has Many"], instance.nested_models.map(&:name)
    end

    test "accepts attributes for one-to-many Active Model by inferring its class_name: through Attribute definition" do
      model = model_class do
        include ActiveModel::Attributes

        attribute :nested_models, NestedModel::ArrayType.new

        accepts_nested_attributes_for :nested_models
      end

      instance = model.new nested_models_attributes: { 0 => { name: "Has Many" } }

      instance.nested_models.each { |model| assert_kind_of NestedModel, model }
      assert_not instance.nested_models.any?(&:persisted?)
      assert_equal ["Has Many"], instance.nested_models.map(&:name)
    end

    test "ignores unassignable attributes for one-to-many inferred through Attribute definition" do
      model = model_class do
        include ActiveModel::Attributes

        attribute :nested_models, NestedModel::ArrayType.new

        accepts_nested_attributes_for :nested_models
      end

      instance = model.new nested_models_attributes: { 0 => { name: "Has Many", _destroy: false } }

      instance.nested_models.each { |model| assert_kind_of NestedModel, model }
      assert_not instance.nested_models.any?(&:persisted?)
      assert_equal ["Has Many"], instance.nested_models.map(&:name)
    end

    test "builds one-to-many Active Model from attributes" do
      model = model_class do
        attr_accessor :has_many_models

        accepts_nested_attributes_for :has_many_models

        def build_has_many_model(attributes)
          NestedModel.new(attributes)
        end
      end

      instance = model.new has_many_models_attributes: {
        0 => { name: "First" },
        1 => { name: "Last" },
      }

      instance.has_many_models.each { |model| assert_kind_of NestedModel, model }
      instance.has_many_models.each { |model| assert_not_predicate model, :persisted? }
      assert_equal ["First", "Last"], instance.has_many_models.map(&:name)
    end

    test "overrides one-to-many inference when array: true" do
      model = model_class do
        attr_accessor :deer

        accepts_nested_attributes_for :deer, array: true, class_name: "NestedModel"
      end

      instance = model.new deer_attributes: {
        0 => { name: "First" },
        1 => { name: "Last" },
      }

      instance.deer.each { |model| assert_kind_of NestedModel, model }
      instance.deer.each { |model| assert_not_predicate model, :persisted? }
      assert_equal ["First", "Last"], instance.deer.map(&:name)
    end

    test "gives precedent to the build method for a one-to-many attributes" do
      model = model_class do
        attr_accessor :has_many_models

        accepts_nested_attributes_for :has_many_models, class_name: "NestedModel"

        def build_has_many_model(attributes)
          NestedStruct.new(attributes[:name])
        end
      end

      instance = model.new has_many_models_attributes: { 0 => { name: "Has Many" } }

      instance.has_many_models.each { |model| assert_kind_of NestedStruct, model }
      assert_equal ["Has Many"], instance.has_many_models.map(&:name)
    end

    test "builds a one-to-many instances excluding nils" do
      model = model_class do
        attr_accessor :has_many_models

        accepts_nested_attributes_for :has_many_models

        def build_has_many_model(attributes)
          NestedModel.new(name: "include") if attributes[:include]
        end
      end

      instance = model.new has_many_models_attributes: {
        0 => { include: true },
        1 => { include: false },
      }

      instance.has_many_models.each { |model| assert_kind_of NestedModel, model }
      instance.has_many_models.each { |model| assert_not_predicate model, :persisted? }
      assert_equal ["include"], instance.has_many_models.map(&:name)
    end

    test "builds a one-to-many instances using the reject_if: option" do
      model = model_class do
        attr_accessor :has_many_models

        accepts_nested_attributes_for :has_many_models, class_name: "NestedModel",
          reject_if: -> (attributes) { attributes[:name] == "reject" }
      end

      instance = model.new has_many_models_attributes: {
        0 => { name: "reject" },
        1 => { name: "include" },
      }

      instance.has_many_models.each { |model| assert_kind_of NestedModel, model }
      instance.has_many_models.each { |model| assert_not_predicate model, :persisted? }
      assert_equal ["include"], instance.has_many_models.map(&:name)
    end

    test "raises TooManyModels if one-to-many is larger than configured limit:" do
      model = model_class do
        attr_accessor :has_many_models

        accepts_nested_attributes_for :has_many_models, class_name: "NestedModel",
          limit: 1
      end

      assert_raises ActiveModel::NestedAttributes::TooManyModels do
        model.new has_many_models_attributes: {
          0 => { name: "ignored" },
          1 => { name: "ignored" },
        }
      end
    end

    test "raises TooManyModels if one-to-many is larger than Symbol limit:" do
      model = model_class do
        attr_accessor :has_many_models

        accepts_nested_attributes_for :has_many_models, class_name: "NestedModel",
          limit: :models_limit

        def models_limit
          1
        end
      end

      assert_raises ActiveModel::NestedAttributes::TooManyModels do
        model.new has_many_models_attributes: {
          0 => { name: "ignored" },
          1 => { name: "ignored" },
        }
      end
    end

    test "raises TooManyModels if one-to-many is larger than Proc limit:" do
      model = model_class do
        attr_accessor :has_many_models

        accepts_nested_attributes_for :has_many_models, class_name: "NestedModel",
          limit: -> { 1 }
      end

      assert_raises ActiveModel::NestedAttributes::TooManyModels do
        model.new has_many_models_attributes: {
          0 => { name: "ignored" },
          1 => { name: "ignored" },
        }
      end
    end

    test "base has empty nested_attributes_options" do
      model = model_class

      assert_equal({}, model.nested_attributes_options)
    end

    test "replaces nested_attributes_options[:reject_if] with a proc" do
      model = model_class do
        attr_accessor :has_one_model

        accepts_nested_attributes_for :has_one_model, class_name: "NestedModel", reject_if: :all_blank
      end

      assert_equal ActiveModel::NestedAttributes::ClassMethods::REJECT_ALL_BLANK_PROC,
        model.nested_attributes_options.dig(:has_one_model, :reject_if)
    end

    test "does not build a new model if reject_if: :all_blank returns false" do
      model = model_class do
        attr_accessor :has_many_models

        accepts_nested_attributes_for :has_many_models, class_name: "NestedModel", reject_if: :all_blank
      end

      instance = model.new has_many_models_attributes: { 0 => { name: "" } }

      assert_empty instance.has_many_models
    end

    test "builds a new model if reject_if: :all_blank is truthy" do
      model = model_class do
        attr_accessor :has_many_models

        accepts_nested_attributes_for :has_many_models, class_name: "NestedModel", reject_if: :all_blank
      end

      instance = model.new has_many_models_attributes: { 0 => { name: "valid" } }

      assert_equal ["valid"], instance.has_many_models.map(&:name)
    end

    test "raises an ArgumentError for one-to-many attributes that are not Hash or Array" do
      model = model_class do
        attr_accessor :has_many_models

        accepts_nested_attributes_for :has_many_models, class_name: "NestedModel"
      end

      assert_raises ArgumentError, match: "Hash or Array expected for `has_many_models` attributes, got Integer" do
        model.new has_many_models_attributes: 1
      end
    end

    test "raises an ArgumentError for undeclared attributes" do
      assert_raises ArgumentError, match: "No attribute found for name `undeclared`. Has it been defined yet?" do
        model_class.accepts_nested_attributes_for :undeclared
      end
    end

    test "raises an ArgumentError for when the class_name: option is neither a String nor a Class" do
      model = model_class do
        attr_accessor :unknown

        accepts_nested_attributes_for :unknown, class_name: :invalid
      end

      assert_raises ArgumentError, match: "Cannot build attribute `unknown` with class_name: invalid" do
        model.new unknown_attributes: { ignored: true }
      end
    end

    test "raises an ArgumentError for when the class_name: option is missing" do
      model = model_class do
        attr_accessor :unknown

        accepts_nested_attributes_for :unknown
      end

      assert_raises ArgumentError, match: "Cannot build attribute `unknown`. Specify a class_name: option or define `#build_unknown`" do
        model.new unknown_attributes: { ignored: true }
      end
    end

    test "raises an UnknownAttributeError for undeclared attributes on the nested model" do
      model = model_class do
        attr_accessor :has_one_model

        accepts_nested_attributes_for :has_one_model, class_name: "NestedModel"
      end

      assert_raises ActiveModel::UnknownAttributeError, match: "unknown attribute 'not_declared' for NestedModel." do
        model.new(has_one_model_attributes: { not_declared: true })
      end
    end

    test "defaults to allow_destroy: false" do
      model = model_class do
        attr_accessor :has_one_model

        accepts_nested_attributes_for :has_one_model, class_name: "NestedModel"
      end

      attributes = { "name" => "Has One" }
      nested_model = NestedModel.new(attributes)
      instance = model.new(has_one_model: nested_model)

      instance.assign_attributes(has_one_model_attributes: attributes.merge("_destroy" => true))

      assert_equal attributes, instance.has_one_model.attributes
    end

    test "supports allow_destroy: true with a model" do
      model = model_class do
        attr_accessor :has_one_model

        accepts_nested_attributes_for :has_one_model, class_name: "NestedModel", allow_destroy: true
      end
      instance = model.new(has_one_model: NestedModel.new(name: "Has One"))

      instance.assign_attributes(has_one_model_attributes: { "_destroy" => true })

      assert_nil instance.has_one_model
    end

    test "supports allow_destroy: true with a record" do
      model = model_class do
        attr_accessor :has_one_record

        accepts_nested_attributes_for :has_one_record, class_name: "NestedRecord", allow_destroy: true
      end
      instance = model.new(has_one_record: NestedRecord.new(name: "Has One"))

      instance.assign_attributes(has_one_record_attributes: { "_destroy" => true })

      assert_predicate instance.has_one_record, :marked_for_destruction?
      assert_predicate instance.has_one_record, :_destroy
    end

    test "marks a record for destruction regardless of the return value of mark_for_destruction" do
      record_class = Class.new(NestedRecord) do
        def mark_for_destruction
          super
          nil
        end
      end
      model = model_class do
        attr_accessor :has_one_record

        accepts_nested_attributes_for :has_one_record, class_name: record_class, allow_destroy: true
      end
      instance = model.new(has_one_record: record_class.new(name: "Has One"))

      instance.assign_attributes(has_one_record_attributes: { "_destroy" => true })

      assert_predicate instance.has_one_record, :marked_for_destruction?
    end

    test "accepts an Array of attributes for one-to-many" do
      model = model_class do
        attr_accessor :nested_models

        accepts_nested_attributes_for :nested_models
      end

      instance = model.new nested_models_attributes: [{ name: "First" }, { name: "Last" }]

      assert_equal ["First", "Last"], instance.nested_models.map(&:name)
    end

    test "accepts permitted parameters assigned directly to the writer" do
      parameters_class = Struct.new(:to_h) do
        def permitted?
          true
        end
      end
      model = model_class do
        attr_accessor :nested_model, :nested_models

        accepts_nested_attributes_for :nested_model, :nested_models
      end

      instance = model.new
      instance.nested_model_attributes = parameters_class.new({ "name" => "One" })
      instance.nested_models_attributes = parameters_class.new({ "0" => { "name" => "Many" } })

      assert_equal "One", instance.nested_model.name
      assert_equal ["Many"], instance.nested_models.map(&:name)
    end

    test "raises an ArgumentError for one-to-one attributes that are not a Hash" do
      model = model_class do
        attr_accessor :nested_model

        accepts_nested_attributes_for :nested_model
      end

      assert_raises ArgumentError, match: "Hash expected for `nested_model` attributes, got NilClass" do
        model.new nested_model_attributes: nil
      end
    end

    test "gives precedent to the class_name: option over inflection" do
      model = model_class do
        attr_accessor :nested_model, :nested_models

        accepts_nested_attributes_for :nested_model, :nested_models, class_name: "NestedRecord"
      end

      instance = model.new nested_model_attributes: { name: "One" }, nested_models_attributes: [{ name: "Many" }]

      assert_instance_of NestedRecord, instance.nested_model
      assert_instance_of NestedRecord, instance.nested_models.first
    end

    test "builds models for attributes without a declared type when including Attributes" do
      model = model_class do
        include ActiveModel::Attributes

        attr_accessor :nested_model
        attribute :nested_models

        accepts_nested_attributes_for :nested_model, :nested_models
      end

      instance = model.new nested_model_attributes: { name: "One" }, nested_models_attributes: [{ name: "Many" }]

      assert_instance_of NestedModel, instance.nested_model
      assert_instance_of NestedModel, instance.nested_models.first
    end

    test "applies reject_if: and allow_destroy: to one-to-many inferred through Attribute definition" do
      model = model_class do
        include ActiveModel::Attributes

        attribute :nested_models, NestedModel::ArrayType.new

        accepts_nested_attributes_for :nested_models, allow_destroy: true, reject_if: :all_blank
      end

      instance = model.new nested_models_attributes: [
        { name: "include" },
        { name: "" },
        { name: "destroy", _destroy: "1" },
      ]

      assert_equal ["include"], instance.nested_models.map(&:name)
    end

    test "counts a single Hash with an id as one model against limit:" do
      model = model_class do
        attr_accessor :has_many_models

        accepts_nested_attributes_for :has_many_models, limit: 1

        def build_has_many_model(attributes)
          NestedModel.new(attributes.except(:id))
        end
      end

      instance = model.new has_many_models_attributes: { id: "1", name: "Only" }

      assert_equal ["Only"], instance.has_many_models.map(&:name)
    end

    test "subclass declarations do not change the nested_attributes_options of the parent" do
      parent = model_class do
        attr_accessor :nested_model

        accepts_nested_attributes_for :nested_model
      end
      child = Class.new(parent) do
        accepts_nested_attributes_for :nested_model, allow_destroy: true
      end

      assert_equal false, parent.nested_attributes_options.dig(:nested_model, :allow_destroy)
      assert_equal true, child.nested_attributes_options.dig(:nested_model, :allow_destroy)
    end

    test "resolves classes relative to the namespace of the model" do
      instance = NestedNamespace::Parent.new(
        nested_model_attributes: { name: "One" },
        nested_models_attributes: [{ name: "Many" }],
        named_model_attributes: { name: "Named" }
      )

      assert_instance_of NestedNamespace::NestedModel, instance.nested_model
      assert_instance_of NestedNamespace::NestedModel, instance.nested_models.first
      assert_instance_of NestedNamespace::NestedModel, instance.named_model
    end

    test "does not infer a module as the class of an attribute" do
      model = model_class do
        attr_accessor :kernel

        accepts_nested_attributes_for :kernel
      end

      assert_raises ArgumentError, match: "Cannot build attribute `kernel`" do
        model.new kernel_attributes: { name: "ignored" }
      end
    end

    test "raises an ArgumentError for unknown options" do
      assert_raises ArgumentError, match: "Unknown key: :allow_destory" do
        model_class do
          attr_accessor :nested_model

          accepts_nested_attributes_for :nested_model, allow_destory: true
        end
      end
    end

    test "attributes writers can be overridden and call super" do
      model = model_class do
        attr_accessor :nested_model

        accepts_nested_attributes_for :nested_model

        def nested_model_attributes=(attributes)
          super(attributes.merge(name: "Overridden"))
        end
      end

      instance = model.new nested_model_attributes: { name: "Original" }

      assert_equal "Overridden", instance.nested_model.name
    end

    test "replaces an existing one-to-one model that does not support assign_attributes" do
      model = model_class do
        attr_accessor :has_one_model

        accepts_nested_attributes_for :has_one_model, allow_destroy: true

        def build_has_one_model(attributes)
          NestedStruct.new(attributes[:name])
        end
      end
      instance = model.new has_one_model_attributes: { name: "First" }

      instance.has_one_model_attributes = { name: "Second" }
      assert_equal "Second", instance.has_one_model.name

      instance.has_one_model_attributes = { _destroy: "1" }
      assert_nil instance.has_one_model
    end

    test "marks and retains an existing one-to-many model with a matching id" do
      existing = identified_record_class.new(id: 1, name: "Existing")
      instance = identified_records_parent_class.new records: [existing]

      instance.records_attributes = [{ name: "New" }, { id: "1", name: "Changed", _destroy: "1" }]

      assert_equal ["Changed", "New"], instance.records.map(&:name)
      assert_same existing, instance.records.first
      assert_equal 1, existing.id
      assert_predicate existing, :marked_for_destruction?
      assert_not_predicate instance.records.last, :marked_for_destruction?
    end

    test "updates matching one-to-many models and retains the others" do
      first = identified_record_class.new(id: 1, name: "First")
      second = identified_record_class.new(id: 2, name: "Second")
      original = [first, second].freeze
      instance = identified_records_parent_class.new records: original

      instance.records_attributes = [{ name: "New" }, { id: "2" }, { id: "1", name: "Changed" }]

      assert_equal ["Changed", "Second", "New"], instance.records.map(&:name)
      assert_same first, instance.records.first
      assert_same second, instance.records[1]
      assert_equal [1, 2, nil], instance.records.map(&:id)
      assert_equal [first, second], original
    end

    test "builds one-to-many models for ids that do not match" do
      existing = identified_record_class.new(id: 1, name: "Existing")
      instance = identified_records_parent_class.new records: [existing]

      instance.records_attributes = [{ id: "2", name: "Unmatched" }]

      assert_equal [[1, "Existing"], ["2", "Unmatched"]], instance.records.map { |record| [record.id, record.name] }
    end

    test "leaves matching one-to-many models unchanged when rejected" do
      model = model_class do
        attr_accessor :records

        accepts_nested_attributes_for :records, reject_if: -> (attributes) { attributes[:name] == "reject" }
      end
      existing = identified_record_class.new(id: 1, name: "Existing")
      instance = model.new records: [existing]

      instance.records_attributes = [{ id: "1", name: "reject" }]

      assert_equal [existing], instance.records
      assert_equal "Existing", existing.name
    end

    test "replaces matching one-to-many models that do not support assign_attributes" do
      struct = Struct.new(:id, :name)
      model = model_class do
        attr_accessor :records

        accepts_nested_attributes_for :records

        define_method(:build_record) { |attributes| struct.new(attributes[:id], attributes[:name]) }
      end
      instance = model.new records: [struct.new(1, "First"), struct.new(2, "Second")]

      instance.records_attributes = [{ id: "1", name: "Changed" }]

      assert_equal ["Changed", "Second"], instance.records.map(&:name)
    end

    test "merges one-to-many models inferred through Attribute definition" do
      model = model_class do
        include ActiveModel::Attributes

        attribute :nested_models, NestedModel::ArrayType.new

        accepts_nested_attributes_for :nested_models
      end
      instance = model.new nested_models_attributes: [{ name: "First" }]
      first = instance.nested_models.first

      instance.nested_models_attributes = [{ name: "Second" }]

      assert_equal ["First", "Second"], instance.nested_models.map(&:name)
      assert_same first, instance.nested_models.first
    end

    test "builds, marks, and retains a one-to-many model without a matching id" do
      instance = identified_records_parent_class.new records_attributes: [{ id: "1", _destroy: "1" }]

      assert_equal ["1"], instance.records.map(&:id)
      assert_predicate instance.records.first, :marked_for_destruction?
    end

    test "marks and retains one-to-many models inferred through Attribute definition" do
      record_class = identified_record_class
      type = Class.new(ActiveModel::Type::Value) do
        define_method(:cast_value) do |value|
          case value
          when Array then value.map { |element| cast(element) }
          when Hash then record_class.new(value)
          else value
          end
        end
      end
      model = model_class do
        include ActiveModel::Attributes

        attribute :records, type.new

        accepts_nested_attributes_for :records, allow_destroy: true
      end

      instance = model.new records_attributes: [{ name: "New" }, { id: "1", _destroy: "1" }]

      assert_equal [nil, "1"], instance.records.map(&:id)
      assert_equal [nil, true], instance.records.map(&:marked_for_destruction?)
    end

    test "ignores _destroy for one-to-many attributes without an id" do
      instance = identified_records_parent_class.new records_attributes: [{ name: "Keep" }, { name: "Drop", _destroy: "1" }]

      assert_equal ["Keep"], instance.records.map(&:name)
    end

    test "does not mark one-to-many models for destruction when allow_destroy: false" do
      instance = identified_records_parent_class(allow_destroy: false).new records_attributes: [{ id: "1", _destroy: "1" }]

      assert_equal ["1"], instance.records.map(&:id)
      assert_not_predicate instance.records.first, :marked_for_destruction?
    end

    test "omits one-to-many models that do not support mark_for_destruction" do
      existing = identified_class.new(id: 1, name: "Existing")
      instance = identified_records_parent_class(class_name: identified_class).new records: [existing]

      instance.records_attributes = [{ id: "1", _destroy: "1" }, { id: "2", _destroy: "1" }]

      assert_empty instance.records
    end

    test "updates an existing one-to-one model when the id matches" do
      existing = identified_class.new(id: 2, name: "Before")
      instance = identified_parent_class.new(identified: existing)

      instance.identified_attributes = { id: "2", name: "After" }

      assert_same existing, instance.identified
      assert_equal "After", existing.name
      assert_equal 2, existing.id
    end

    test "raises ModelNotFound when the id does not match the existing one-to-one model" do
      existing = identified_class.new(id: 2, name: "Before")
      instance = identified_parent_class.new(identified: existing)

      [{ id: "1", name: "After" }, { id: "1", _destroy: "1" }].each do |attributes|
        assert_raises ActiveModel::NestedAttributes::ModelNotFound, match: 'Couldn\'t find `identified` with ID="1"' do
          instance.identified_attributes = attributes
        end
      end

      assert_same existing, instance.identified
      assert_equal "Before", existing.name
      assert_equal 2, existing.id
    end

    test "raises ModelNotFound when an id is given without an existing one-to-one model" do
      assert_raises ActiveModel::NestedAttributes::ModelNotFound do
        identified_parent_class.new identified_attributes: { id: "1", name: "New" }
      end
    end

    test "ignores a blank id for one-to-one models" do
      instance = identified_parent_class.new identified_attributes: { id: "", name: "New" }

      assert_equal "New", instance.identified.name
      assert_nil instance.identified.id

      instance.identified.id = 2
      instance.identified_attributes = { id: "", name: "Updated" }

      assert_equal "Updated", instance.identified.name
      assert_equal 2, instance.identified.id
    end

    def identified_class
      @identified_class ||= Class.new(NestedModel) { attr_accessor :id }
    end

    def identified_record_class
      @identified_record_class ||= Class.new(NestedRecord) { attr_accessor :id }
    end

    def identified_records_parent_class(class_name: identified_record_class, allow_destroy: true)
      model_class do
        attr_accessor :records

        accepts_nested_attributes_for :records, class_name: class_name, allow_destroy: allow_destroy
      end
    end

    def identified_parent_class
      class_name = identified_class

      model_class do
        attr_accessor :identified

        accepts_nested_attributes_for :identified, class_name: class_name, allow_destroy: true
      end
    end

    def model_class(&block)
      Class.new do
        include ActiveModel::Model
        include ActiveModel::NestedAttributes

        class_eval(&block) unless block.nil?
      end
    end
  end
end
