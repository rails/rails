# frozen_string_literal: true

require "helper"
require "support/stubs/strong_parameters"

class ActionControllerParametersSerializerTest < ActiveSupport::TestCase
  class ClassWithPermitted
    def self.permitted?
    end
  end

  setup do
    @original_serializers = ActiveJob::Serializers.serializers
    ActiveJob::Serializers.add_serializers ActiveJob::Serializers::ActionControllerParametersSerializer
  end

  teardown do
    ActiveJob::Serializers.serializers = @original_serializers
  end

  test "#serialize? requires both permitted? and to_h" do
    serializer = ActiveJob::Serializers::ActionControllerParametersSerializer.instance

    assert_true serializer.serialize?(Parameters.new(a: 1))
    assert_false serializer.serialize?(ClassWithPermitted)
    assert_false serializer.serialize?({ a: 1 })
    assert_false serializer.serialize?("a")
  end

  test "#serialize serializes parameters as a hash with indifferent access" do
    parameters = Parameters.new(a: 1)

    assert_equal(
      { "a" => 1, "_aj_hash_with_indifferent_access" => true },
      ActiveJob::Arguments.serialize([parameters]).first
    )
  end

  # Regression test to #48561
  test "a class with permitted? defined is still serialized as a class" do
    serialized = ActiveJob::Arguments.serialize([ClassWithPermitted])

    assert_equal [ ClassWithPermitted ], ActiveJob::Arguments.deserialize(serialized)
  end
end
