# frozen_string_literal: true

require "test_helper"

class ActionText::AttachableTest < ActiveSupport::TestCase
  test "as_json is a hash when the attachable is persisted" do
    freeze_time do
      attachable = ActiveStorage::Blob.create_after_unfurling!(io: StringIO.new("test"), filename: "test.txt", key: 123)
      attributes = {
        id: attachable.id,
        key: "123",
        filename: "test.txt",
        content_type: "text/plain",
        metadata: { identified: true },
        service_name: "test",
        byte_size: 4,
        checksum: "CY9rzUYh03PK3k6DJie09g==",
        created_at: Time.zone.now.as_json,
        attachable_sgid: attachable.attachable_sgid
      }.deep_stringify_keys

      assert_equal attributes, attachable.as_json
    end
  end

  test "as_json is a hash when the attachable is a new record" do
    attachable = ActiveStorage::Blob.build_after_unfurling(io: StringIO.new("test"), filename: "test.txt", key: 123)
    attributes = {
      id: nil,
      key: "123",
      filename: "test.txt",
      content_type: "text/plain",
      metadata: { identified: true },
      service_name: "test",
      byte_size: 4,
      checksum: "CY9rzUYh03PK3k6DJie09g==",
      created_at: nil,
      attachable_sgid: nil
    }.deep_stringify_keys

    assert_equal attributes, attachable.as_json
  end

  test "attachable_sgid is included in as_json when only option is nil or includes attachable_sgid" do
    attachable = ActiveStorage::Blob.create_after_unfurling!(io: StringIO.new("test"), filename: "test.txt", key: 123)

    assert_equal({ "id" => attachable.id }, attachable.as_json(only: :id))
    assert_equal({ "id" => attachable.id }, attachable.as_json(only: [:id]))
    assert_equal(attachable.as_json.except("attachable_sgid"), attachable.as_json(except: :attachable_sgid))
    assert_equal(attachable.as_json.except("attachable_sgid"), attachable.as_json(except: [:attachable_sgid]))
  end

  test "read_attribute_for_serialization returns the attribute" do
    attachable = ActiveStorage::Blob.create_after_unfurling!(io: StringIO.new("test"), filename: "test.txt", key: 123)

    assert_equal(attachable.key, attachable.read_attribute_for_serialization(:key))
  end

  test "from_attachable_sgids locates subsequent attachables when a block locator returns nil" do
    external_attachable = Struct.new(:id) do
      include GlobalID::Identification
      include ActionText::Attachable
    end

    stub_const(Object, :ExternalAttachable, external_attachable, exists: false) do
      first = ExternalAttachable.new("1")
      missing = ExternalAttachable.new("2")
      last = ExternalAttachable.new("3")

      GlobalID::Locator.use(:external) do |gid, _options|
        case gid.model_id
        when "1" then first
        when "3" then last
        end
      end

      first_sgid = SignedGlobalID.create(first, app: "external", for: ActionText::Attachable::LOCATOR_NAME).to_s
      missing_sgid = SignedGlobalID.create(missing, app: "external", for: ActionText::Attachable::LOCATOR_NAME).to_s
      last_sgid = SignedGlobalID.create(last, app: "external", for: ActionText::Attachable::LOCATOR_NAME).to_s

      assert_equal(
        { first_sgid => first, last_sgid => last },
        ActionText::Attachable.from_attachable_sgids([ first_sgid, missing_sgid, last_sgid ])
      )
      assert_equal(
        { last_sgid => last },
        ActionText::Attachable.from_attachable_sgids([ missing_sgid, last_sgid ])
      )
    end
  ensure
    GlobalID::Locator.instance_variable_get(:@locators).delete("external")
  end

  test "from_attachable_sgids locates attachables with composite primary keys and subsequent attachables" do
    composite_attachable = Struct.new(:id) do
      include GlobalID::Identification
      include ActionText::Attachable

      class << self
        attr_accessor :records

        def primary_key
          [ :tenant_id, :id ]
        end

        def where(conditions)
          ids = conditions[primary_key]
          records.select { |record| ids.include?(record.id.map(&:to_s)) }
        end
      end
    end

    stub_const(Object, :CompositeAttachable, composite_attachable, exists: false) do
      composite = CompositeAttachable.new([ 1, 2 ])
      missing_composite = CompositeAttachable.new([ 1, 999 ])
      CompositeAttachable.records = [ composite ]
      person = Person.create!(name: "Javan")

      composite_sgid = composite.attachable_sgid
      missing_composite_sgid = missing_composite.attachable_sgid
      person_sgid = person.attachable_sgid

      assert_equal(
        { composite_sgid => composite, person_sgid => person },
        ActionText::Attachable.from_attachable_sgids([ composite_sgid, missing_composite_sgid, person_sgid ])
      )
    end
  end
end
