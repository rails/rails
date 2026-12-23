# frozen_string_literal: true

require "cases/helper"
require "active_model/attribute_set"
require "active_model/attribute_mutation_tracker"
require "active_model/attribute/user_provided_default"
require "active_support/testing/isolation"
require "active_support/testing/ractors_assertions"
require "json"

module ActiveModel
  class AttributeSetTest < ActiveModel::TestCase
    test "building a new set from raw attributes" do
      builder = AttributeSet::Builder.new({ "foo" => Type::Integer.new, "bar" => Type::Float.new }, AttributeSet.new(IndexedRow::Mutable[{}]), ["foo", "bar"])
      attributes = builder.build_from_indexed_row(builder.row_from_hash("foo" => "1.1", "bar" => "2.2"))

      assert_equal 1, attributes["foo"].value
      assert_equal 2.2, attributes["bar"].value
      assert_equal "foo", attributes["foo"].name
      assert_equal "bar", attributes["bar"].name
    end

    test "checking an unread row for changes does not build attributes" do
      builder = AttributeSet::Builder.new({ "a" => Type::String.new, "b" => Type::String.new }, AttributeSet.new(IndexedRow::Mutable[{}]), [])
      set = builder.build_from_row(["one", nil], builder.indexes)
      tracker = AttributeMutationTracker.new(set)

      2.times { assert_not_predicate tracker, :any_changes? }
      assert_empty set.instance_variable_get(:@attributes).compact

      assert_nil set.fetch_value("b")
      assert_equal ["b"], set.accessed

      set.fetch_value("a") << "!"
      assert_predicate tracker, :any_changes?
      assert_equal({ "a" => ["one", "one!"] }, tracker.changes)
    end

    test "a concurrent dirty check keeps the attribute built on first read" do
      builder = AttributeSet::Builder.new({ "a" => Type::String.new }, AttributeSet.new(IndexedRow::Mutable[{}]), [])
      set = builder.build_from_row(["one"], builder.indexes)
      tracker = AttributeMutationTracker.new(set)
      assert_not_predicate tracker, :any_changes?

      entered = Queue.new
      resume = Queue.new
      paused = false
      set.define_singleton_method(:lookup) do |index|
        attribute = super(index)
        unless paused
          paused = true
          entered << true
          resume.pop(timeout: 5) || raise("dirty check did not resume")
        end
        attribute
      end

      single_attribute_check = Thread.new { tracker.changed?("a") }
      begin
        assert entered.pop(timeout: 5), "dirty check did not reach the lookup"
        value = set.fetch_value("a")
      ensure
        resume << true
        single_attribute_check.join
      end

      assert_not single_attribute_check.value
      value << "!"
      assert_same value, set.fetch_value("a")
      assert_equal({ "a" => ["one", "one!"] }, tracker.changes)
    end

    test "checking a partly read set for changes does not build attributes" do
      set = build_strings({ "a" => "one", "b" => "two", "c" => nil, "d" => "four" })
      tracker = AttributeMutationTracker.new(set)
      set.fetch_value("a")
      assert_nil set.fetch_value("c")

      assert_not_predicate tracker, :any_changes?
      assert_empty tracker.changed_attribute_names
      assert_empty tracker.changed_values
      assert_empty tracker.changes
      assert_nil tracker.change_to_attribute("a")
      assert_not tracker.changed?("a")
      assert_empty built_attributes(set)

      # Looking an unread attribute up by name only builds that one.
      assert_not tracker.changed?("b")
      assert_equal "four", tracker.original_value("d")
      assert_equal ["b", "d"], built_attributes(set)
      assert_equal ["a", "c"], set.accessed
    end

    test "checking a written set for changes only builds the written attribute" do
      set = build_strings({ "a" => "one", "b" => "two", "c" => "three" })
      tracker = AttributeMutationTracker.new(set)
      set.write_from_user("b", "changed")

      assert_predicate tracker, :any_changes?
      assert_equal ["b"], tracker.changed_attribute_names
      assert_equal({ "b" => "two" }, tracker.changed_values)
      assert_equal({ "b" => ["two", "changed"] }, tracker.changes)
      assert tracker.changed?("b", from: "two", to: "changed")
      assert_equal ["b"], built_attributes(set)
    end

    test "values changed in place are changes, in the order of the attributes" do
      set = build_strings({ "list" => "[1]", "a" => "one", "b" => "two" }, types: { "list" => CustomMutableType.new })
      tracker = AttributeMutationTracker.new(set)
      set.fetch_value("b") << "!"
      set.fetch_value("a")
      set.fetch_value("list") << 2

      assert_equal({ "list" => [[1], [1, 2]], "b" => ["two", "two!"] }, tracker.changes)
      assert_equal ["list", "b"], tracker.changes.keys

      set.fetch_value("b").chop!
      assert_equal ["list"], tracker.changed_attribute_names
    end

    test "checking for changes detaches a set from the row it was loaded with" do
      [
        ->(tracker) { tracker.changed_attribute_names },
        ->(tracker) { tracker.changed?("a") }
      ].each do |check|
        row = ["one", "two"]
        builder = strings_builder("a", "b")
        set = builder.build_from_row(row, builder.indexes)
        tracker = AttributeMutationTracker.new(set)
        set.fetch_value("a")

        check.call(tracker)
        row.replace(["x", "y"])

        assert_empty tracker.changes
        assert_equal "two", set.fetch_value("b")
        assert_equal "two", tracker.original_value("b")
      end
    end

    test "forced changes on initialized, uninitialized and unknown attributes" do
      set = build_strings({ "a" => "one", "b" => nil }, names: ["a", "b", "missing"])
      tracker = AttributeMutationTracker.new(set)
      %w[a b missing unknown].each { |name| tracker.force_change(name) }

      assert_equal ["a", "b"], tracker.changed_attribute_names
      assert_equal({ "a" => ["one", "one"], "b" => [nil, nil] }, tracker.changes)
      assert_predicate tracker, :any_changes?
      assert tracker.changed?("missing")
      assert tracker.changed?("unknown")

      tracker.forget_change("a")
      assert_equal ["b"], tracker.changed_attribute_names
    end

    test "dirty checks fall back to building attributes for other kinds of sets" do
      build = -> { %w[one two].zip(%w[a b]).to_h { |value, name| [name, Attribute.from_database(name, value, Type::String.new)] } }
      writable = AttributeSet.new(IndexedRow::Mutable[build.call])
      reindexed = ReindexedAttributeSet.new(build_strings({ "a" => "one" }), build_strings({ "a" => "x", "b" => "two" }))

      [writable, reindexed].each do |set|
        tracker = AttributeMutationTracker.new(set)
        assert_not_predicate tracker, :any_changes?
        set.fetch_value("a") << "!"
        set.write_from_user("b", "changed")

        assert_equal({ "a" => ["one", "one!"], "b" => ["two", "changed"] }, tracker.changes)
        assert_equal "one", tracker.original_value("a")
      end

      hash = build.call
      tracker = AttributeMutationTracker.new(hash)
      assert_not_predicate tracker, :any_changes?
      hash["a"] = hash["a"].with_value_from_user("changed")
      assert_equal ["a"], tracker.changed_attribute_names
      assert_equal "one", tracker.original_value("a")

      read_only = AttributeSet.new(IndexedRow::Mutable[build.call]).read_only
      assert_not_predicate AttributeMutationTracker.new(read_only), :any_changes?
    end

    test "forgetting assignments only builds the changed attributes" do
      set = build_strings({ "a" => "one", "b" => "two", "c" => "three", "d" => "four" })
      set.fetch_value("a")
      set.fetch_value("b") << "!"
      set.write_from_user("c", "changed")

      forgotten = set.forgetting_assignments

      assert_equal ["b", "c"], built_attributes(set)
      assert_equal ["b", "c"], built_attributes(forgotten)
      assert_empty forgotten.accessed
      assert_equal set.map(&:forgetting_assignment), forgotten
      assert_equal({ "a" => "one", "b" => "two!", "c" => "changed", "d" => "four" }, forgotten.to_hash)
    end

    test "forgetting assignments keeps the changes on the original set" do
      set = build_strings({ "list" => "[1]", "a" => "one", "b" => "two" }, types: { "list" => CustomMutableType.new })
      tracker = AttributeMutationTracker.new(set)
      set.fetch_value("list") << 2
      set.fetch_value("a") << "!"
      unchanged = set.fetch_value("b")

      forgotten = set.forgetting_assignments
      new_tracker = AttributeMutationTracker.new(forgotten)

      assert_not_predicate new_tracker, :any_changes?
      assert_equal({ "list" => [[1], [1, 2]], "a" => ["one", "one!"] }, tracker.changes)

      # The new set casts its own values, so it doesn't share changes made in
      # place with the original.
      %w[list a b].each { |name| assert_not_same set.fetch_value(name), forgotten.fetch_value(name) }
      forgotten.fetch_value("list") << 3
      forgotten.fetch_value("b") << "?"
      assert_equal "two", unchanged
      assert_equal({ "list" => [[1, 2], [1, 2, 3]], "b" => ["two", "two?"] }, new_tracker.changes)
      assert_equal({ "list" => [[1], [1, 2]], "a" => ["one", "one!"] }, tracker.changes)
    end

    test "forgetting assignments detaches a set from the row it was loaded with" do
      row = ["one", "two"]
      builder = strings_builder("a", "b")
      set = builder.build_from_row(row, builder.indexes)
      set.write_from_user("a", "changed")

      forgotten = set.forgetting_assignments
      row.replace(["x", "y"])

      assert_equal "two", forgotten.fetch_value("b")
      assert_equal "two", set.fetch_value("b")
      assert_equal "one", AttributeMutationTracker.new(set).original_value("a")
    end

    test "attributes that aren't used are never built, however often the assignments are forgotten" do
      set = build_strings(20.times.to_h { |i| ["a#{i}", "value"] })

      3.times do |i|
        tracker = AttributeMutationTracker.new(set)
        assert_not_predicate tracker, :any_changes?
        set.fetch_value("a1")
        set.write_from_user("a0", "changed #{i}")

        assert_predicate tracker, :any_changes?
        assert_equal ["a0"], tracker.changed_attribute_names
        set = set.forgetting_assignments
        assert_empty built_attributes(set) - ["a0", "a1"]
      end

      assert_equal ["changed 2", "value", "value"], %w[a0 a1 a19].map { |name| set.fetch_value(name) }
    end

    test "forgetting assignments keeps the state of a subclass" do
      subclass = Class.new(LazyIndexedAttributeSet) do
        attr_reader :label

        def initialize(label, ...)
          super(...)
          @label = label
        end
      end
      builder = strings_builder("a", "b")
      set = subclass.new("label", ["one", "two"], builder.indexes, builder.instance_variable_get(:@from_db_context))
      set.write_from_user("a", "changed")

      forgotten = set.forgetting_assignments
      assert_instance_of subclass, forgotten
      assert_equal "label", forgotten.label
      assert_equal({ "a" => "changed", "b" => "two" }, forgotten.to_hash)
    end

    test "values cast to nil are changes if they're read after a check" do
      type = BlankToNilType.new
      checks = [
        ->(set, tracker) { tracker.any_changes? },
        ->(set, tracker) { tracker.changed?("a") },
        ->(set, tracker) { tracker.original_value("a") },
        ->(set, tracker) { set.write_from_user("b", "changed") && tracker.changes }
      ]

      ["", nil].product(checks) do |raw, check|
        build = -> { build_strings({ "a" => raw, "b" => "two" }, types: { "a" => type }) }

        # Building an attribute with a nil doesn't count as reading it.
        set = build.call
        tracker = AttributeMutationTracker.new(set)
        assert_nil set.fetch_value("a")
        check.call(set, tracker)
        assert_not tracker.changed?("a")
        assert_equal [raw], [set.forgetting_assignments["a"].value_before_type_cast]

        # Reading it again does, like reading it for the first time.
        read_again = [set, tracker]
        set = build.call
        tracker = AttributeMutationTracker.new(set)
        check.call(set, tracker)
        assert_not tracker.changed?("a")

        [read_again, [set, tracker]].each do |checked_set, checked_tracker|
          assert_nil checked_set.fetch_value("a")
          assert checked_tracker.changed?("a")
          assert_equal [nil, nil], checked_tracker.changes["a"]

          forgotten = checked_set.forgetting_assignments
          assert_equal "none", forgotten["a"].value_before_type_cast
          assert_not_predicate AttributeMutationTracker.new(forgotten), :any_changes?
        end

        # Every attribute counts as checked once its assignment is forgotten.
        forgotten = build.call.forgetting_assignments
        assert_nil forgotten.fetch_value("a")
        assert_equal ["a"], AttributeMutationTracker.new(forgotten).changed_attribute_names
      end
    end

    test "a check that stops at a change doesn't count for the attributes after it" do
      type = BlankToNilType.new
      types = { "before" => type, "after" => type }
      set = build_strings({ "before" => "", "a" => "one", "after" => "" }, types: types)
      tracker = AttributeMutationTracker.new(set)
      set.write_from_user("a", "changed")

      2.times { assert_predicate tracker, :any_changes? }
      assert_equal ["a"], built_attributes(set)
      assert_nil set.fetch_value("after")
      assert_equal ["a"], tracker.changed_attribute_names
      assert_equal "", set.forgetting_assignments["after"].value_before_type_cast

      # The ones before it were checked, and so is every attribute by now.
      assert_nil set.fetch_value("before")
      assert_equal ["before", "a"], tracker.changed_attribute_names
      assert_nil set.fetch_value("after")
      assert_equal ["before", "a", "after"], tracker.changed_attribute_names
    end

    test "a check that stops at a change only counts for the attributes it got to in any layout" do
      type = BlankToNilType.new
      indexes = { "a" => 3, "b" => 0, "c" => 1 }.freeze
      defaults = AttributeSet.new(IndexedRow::Mutable.new(indexes, IndexedRow.unset_row(4)))
      builder = AttributeSet::Builder.new({ "a" => Type::String.new, "b" => type, "c" => type }, defaults, [])
      set = builder.build_from_indexed_row(builder.row_from_hash("a" => "one", "b" => "", "c" => ""))
      tracker = AttributeMutationTracker.new(set)
      set.write_from_user("a", "changed")

      assert_predicate tracker, :any_changes?
      assert_nil set.fetch_value("b")
      assert_equal ["a"], tracker.changed_attribute_names

      assert_nil set.fetch_value("c")
      assert_equal ["a", "c"], tracker.changed_attribute_names
      assert_equal ["a", "c"], AttributeMutationTracker.new(set.clone.freeze).changed_attribute_names
    end

    test "a check that stops at a change counts visited out-of-order attributes before it" do
      type = BlankToNilType.new
      indexes = { "a" => 3, "b" => 0, "c" => 1 }.freeze
      defaults = AttributeSet.new(IndexedRow::Mutable.new(indexes, IndexedRow.unset_row(4)))
      builder = AttributeSet::Builder.new({ "a" => type, "b" => Type::String.new, "c" => type }, defaults, [])
      set = builder.build_from_indexed_row(builder.row_from_hash("a" => "", "b" => "one", "c" => ""))
      tracker = AttributeMutationTracker.new(set)
      set.write_from_user("b", "changed")

      assert_predicate tracker, :any_changes?
      assert_nil set.fetch_value("a")
      assert_nil set.fetch_value("c")
      assert_equal ["a", "b"], tracker.changed_attribute_names
      assert_equal ["a", "b"], AttributeMutationTracker.new(set.clone.freeze).changed_attribute_names
    end

    test "attributes are named after their column, not after the string they're looked up with" do
      builder = strings_builder("a", "b", "missing")
      row = builder.row_from_hash("a" => "one", "b" => "two", "extra" => "three")
      preparations = [
        ->(set) { set },
        ->(set) { set.tap { AttributeMutationTracker.new(set).any_changes? } },
        ->(set) { set.tap { set.fetch_value("b") && AttributeMutationTracker.new(set).changes } },
        ->(set) { set.tap { set.write_from_user("b", "changed") }.forgetting_assignments }
      ]
      lookups = [
        ->(set, name) { set[name] },
        ->(set, name) { set.fetch_value(name) },
        ->(set, name) { set.write_from_database(name, "changed") }
      ]

      preparations.product(lookups, %w[a extra missing]) do |prepare, lookup, name|
        set = prepare.call(builder.build_from_indexed_row(row))
        key = +name
        lookup.call(set, key)
        key.replace("other")

        assert_equal name, set[name].name
        assert_equal %w[a b missing extra], set.each_value.map(&:name)
      end
    end

    test "forgetting assignments of a new set reads unchanged defaults from their raw values" do
      type = Type::String.new
      builder = defaults_builder({
        "a" => Attribute.from_database("a", "default", type).freeze,
        "b" => Attribute.from_database("b", nil, type).freeze,
        "c" => Attribute.from_database("c", "other", type).freeze
      })
      set = builder.build_from_initialize
      tracker = AttributeMutationTracker.new(set)

      assert_not_predicate tracker, :any_changes?
      assert_equal %w[a b c], set.keys
      assert set.key?("a")
      assert_empty built_attributes(set)

      set.write_from_user("b", "changed")
      set.fetch_value("c") << "!"
      forgotten = set.forgetting_assignments

      assert_equal({ "b" => [nil, "changed"], "c" => ["other", "other!"] }, tracker.changes)
      assert_empty forgotten.accessed
      assert_equal({ "a" => "default", "b" => "changed", "c" => "other!" }, forgotten.to_hash)
      assert_not_same builder.default_attributes["a"].value, forgotten.fetch_value("a")
      assert_equal "default", builder.build_from_initialize.fetch_value("a")
    end

    test "user provided defaults are changes, and are evaluated once per set" do
      calls = 0
      type = CustomMutableType.new
      builder = defaults_builder({
        "static" => Attribute.from_database("static", nil, Type::String.new).with_user_default("draft"),
        "list" => Attribute.from_database("list", "[]", type).with_user_default(-> { [calls += 1] }),
        "same" => Attribute.from_database("same", "same", Type::String.new).with_user_default("same"),
        "plain" => Attribute.from_database("plain", "plain", Type::String.new)
      })
      set = builder.build_from_initialize
      tracker = AttributeMutationTracker.new(set)
      assert_equal 0, calls

      assert_equal({ "static" => [nil, "draft"], "list" => [[], [1]] }, tracker.changes)
      set.fetch_value("list") << 9
      forgotten = set.forgetting_assignments

      assert_equal [1, 9], forgotten.fetch_value("list")
      assert_equal({ "static" => [nil, "draft"], "list" => [[], [1, 9]] }, tracker.changes)
      assert_not_predicate AttributeMutationTracker.new(forgotten), :any_changes?
      assert_not_includes built_attributes(set), "plain"
      assert_not_includes built_attributes(forgotten), "plain"
      assert_equal 1, calls

      assert_equal [2], builder.build_from_initialize.fetch_value("list")
      builder.default_attributes.values.each { |attribute| assert_not_predicate attribute, :has_been_read? }
    end

    test "defaults of a partly selected row are kept when forgetting assignments" do
      calls = 0
      type = Type::String.new
      builder = defaults_builder({
        "id" => Attribute.from_database("id", nil, Type::Integer.new).freeze,
        "title" => Attribute.from_database("title", nil, type),
        "body" => Attribute.from_database("body", "default", type),
        "static" => Attribute.null("static").with_type(type).with_user_default("draft"),
        "token" => Attribute.null("token").with_type(type).with_user_default(-> { "token #{calls += 1}" }),
        "virtual" => Attribute.null("virtual").with_type(type)
      }, default_keys: %w[id static token virtual])
      set = builder.build_from_indexed_row(builder.row_from_hash("title" => "A title"))
      tracker = AttributeMutationTracker.new(set)
      assert_equal %w[id title static token virtual], set.keys
      assert_empty tracker.changes
      assert_equal 0, calls

      2.times do
        set = set.forgetting_assignments
        assert_equal %w[id title static token virtual], set.keys
        assert_empty set.accessed
        assert_empty AttributeMutationTracker.new(set).changes
      end

      assert_equal({ "id" => nil, "title" => "A title", "static" => "draft", "token" => "token 1", "virtual" => nil }, set.to_hash)
      assert_not set.key?("body")
      assert_raises(MissingAttributeError) { set.fetch_value!("body") }
      assert_equal 1, calls
    end

    test "forgetting assignments keeps the type of a default when the builder's is overridden" do
      builder = defaults_builder({
        "id" => Attribute.from_database("id", nil, Type::Integer.new),
        "code" => Attribute.from_database("code", "007", Type::String.new)
      }).with_types("code" => Type::Integer.new)

      [true, false].each do |read|
        set = builder.build_from_indexed_row(builder.row_from_hash("id" => 1))
        assert_equal "007", set.fetch_value("code") if read
        assert_empty AttributeMutationTracker.new(set).changes

        2.times do
          set = set.forgetting_assignments
          assert_empty AttributeMutationTracker.new(set).changes
        end
        assert_equal "007", set.fetch_value("code")
      end

      # The row's value is still cast with the type it's overridden with.
      set = builder.build_from_indexed_row(builder.row_from_hash("id" => 1, "code" => "007"))
      assert_equal 7, set.forgetting_assignments.fetch_value("code")
    end

    test "assignments to a new set are cast when they're read, also once it's forgotten" do
      builder = defaults_builder({
        "count" => Attribute.from_database("count", "0", Type::Integer.new),
        "name" => Attribute.from_database("name", nil, Type::ImmutableString.new)
      })
      set = builder.build_from_initialize

      [set, set.forgetting_assignments, set.forgetting_assignments.dup, set.forgetting_assignments.deep_dup].each do |assigned|
        count, name = +"12", +"Some"
        assigned.write_from_user("count", count)
        assigned.write_from_user("name", name)
        assert_empty assigned.accessed
        assert_not_predicate name, :frozen?

        count.replace("13")
        name << "one"
        assert_equal [13, "Someone"], [assigned.fetch_value("count"), assigned.fetch_value("name")]
      end
    end

    test "a default that casts to something else is only a change once it's built" do
      type = Class.new(CustomMutableType) do
        def deserialize(value) = value.nil? ? [] : super
        def changed_in_place?(old_value, new_value) = old_value != serialize(new_value)
      end.new
      read = Attribute.from_database("a", nil, type).freeze
      unread = Attribute.from_database("a", nil, type)

      assert_equal ["a"], AttributeMutationTracker.new(defaults_builder({ "a" => read }).build_from_initialize).changed_attribute_names

      set = defaults_builder({ "a" => unread }).build_from_initialize
      tracker = AttributeMutationTracker.new(set)
      assert_empty tracker.changed_attribute_names
      assert_equal [], set.fetch_value("a")
      assert_equal ["a"], tracker.changed_attribute_names
    end

    test "extra columns are tracked and forgotten like the model's attributes" do
      builder = strings_builder("a")
      row = builder.row_from_hash("a" => "one", "extra" => "two", "count" => "3")
      set = builder.build_from_row(row.row, builder.typed_indexes(row.indexes, { "extra" => Type::String.new, "count" => Type::Integer.new }))
      tracker = AttributeMutationTracker.new(set)
      set.fetch_value("extra") << "!"

      forgotten = set.forgetting_assignments
      assert_equal({ "extra" => ["two", "two!"] }, tracker.changes)
      assert_equal ["extra"], built_attributes(set)
      assert_equal({ "a" => "one", "extra" => "two!", "count" => 3 }, forgotten.to_hash)
    end

    test "clones of a tracked set share its attributes" do
      checks = [->(tracker) { tracker.changed_attribute_names }, ->(tracker) { tracker.changed?("a") }]

      checks.product([true, false]) do |check, freeze|
        set = build_strings({ "a" => "one", "b" => "two", "c" => "three" })
        tracker = AttributeMutationTracker.new(set)
        set.fetch_value("a")
        check.call(tracker)

        set.clone(freeze: freeze).fetch_value("b") << "!"
        assert_equal({ "b" => ["two", "two!"] }, tracker.changes)
      end
    end

    test "a frozen set can be checked for changes and forgotten" do
      set = build_strings({ "a" => "one", "b" => "two" })
      set.write_from_user("a", "changed")
      set.freeze
      tracker = AttributeMutationTracker.new(set)
      set.fetch_value("b") << "!"

      assert_equal({ "a" => ["one", "changed"], "b" => ["two", "two!"] }, tracker.changes)
      assert_equal "two", tracker.original_value("b")

      forgotten = set.forgetting_assignments
      assert_not_predicate forgotten, :frozen?
      forgotten.write_from_user("a", "again")
      assert_equal({ "a" => "again", "b" => "two!" }, forgotten.to_hash)
    end

    test "a read shares the value of an attribute that's built while it's casting it" do
      [true, false].each do |checked_before|
        type = PausingType.new
        set = build_strings({ "a" => "one", "b" => "two" }, types: { "a" => type })
        tracker = AttributeMutationTracker.new(set)
        assert_empty tracker.changed_attribute_names if checked_before

        value, _ = while_paused(->(pause) { type.pause = pause; set.fetch_value!("a") }) do
          assert_empty tracker.changed_attribute_names
          assert_equal "one", set["a"].value_before_type_cast
        end
        assert_same value, set.fetch_value("a")
        assert_same value, set["a"].value

        value << "!"
        assert_equal({ "a" => ["one", "one!"] }, tracker.changes)
        assert_equal({ "a" => "one!", "b" => "two" }, set.forgetting_assignments.to_hash)
      end
    end

    test "an attribute shares the value that's cast while it's being built" do
      builds = [
        ->(set, tracker) { set["a"] },
        ->(set, tracker) { tracker.changed?("a") },
        ->(set, tracker) { tracker.original_value("a") },
        ->(set, tracker) { set.values_before_type_cast },
        ->(set, tracker) { set.map(&:itself) }
      ]
      reads = [
        ->(set) { set.fetch_value("a") },
        ->(set) { set.fetch_value!("a") },
        ->(set) { set.fetch_value_at(0) },
        ->(set) { set.fetch_value_at!(0) },
        ->(set) { set.to_hash["a"] }
      ]

      builds.product(reads, [true, false]) do |build, read, checked_before|
        set = build_strings({ "a" => "one", "b" => "two" })
        tracker = AttributeMutationTracker.new(set)
        assert_empty tracker.changed_attribute_names if checked_before

        value = while_building_attribute(-> { build.call(set, tracker) }) { read.call(set) }

        assert_same value, set["a"].value
        assert_same value, set.fetch_value("a")
        assert_empty tracker.changes

        value << "!"
        assert_equal({ "a" => ["one", "one!"] }, tracker.changes)
        assert_equal({ "a" => "one!", "b" => "two" }, set.forgetting_assignments.to_hash)
      end
    end

    test "a nil that's cast while its attribute is being built doesn't count as a change" do
      type = BlankToNilType.new
      set = build_strings({ "a" => "" }, types: { "a" => type })

      assert_nil while_building_attribute(-> { set["a"] }) { set.fetch_value("a") }
      assert_empty AttributeMutationTracker.new(set).changes
      assert_equal ["a"], set.accessed
    end

    test "concurrent first reads return the same value" do
      type = PausingType.new
      set = build_strings({ "a" => "one" }, types: { "a" => type })

      first, second = while_paused(->(pause) { type.pause = pause; set.fetch_value("a") }) { set.fetch_value("a") }
      assert_same first, second
      assert_same first, set.fetch_value("a")
    end

    test "concurrent dirty checks don't lose changes made in place" do
      set = build_strings(20.times.to_h { |i| ["a#{i}", "value"] })
      tracker = AttributeMutationTracker.new(set)
      done = false
      checks = 3.times.map do
        Thread.new do
          until done
            tracker.any_changes?
            tracker.changes
            Thread.pass
          end
        end
      end

      names = 20.times.map { |i| "a#{i}" }
      names.each do |name|
        set.fetch_value(name) << "!"
        Thread.pass
      end
      done = true
      checks.each(&:join)

      assert_equal names, tracker.changed_attribute_names
      assert_equal names.index_with { "value!" }, set.to_hash
    ensure
      checks&.each { |check| check.kill.join }
    end

    test "building with custom types" do
      builder = AttributeSet::Builder.new({ "foo" => Type::Float.new }, AttributeSet.new(IndexedRow::Mutable[{}]), ["foo"])
      row = builder.row_from_hash("foo" => "3.3", "bar" => "4.4")
      attributes = builder.build_from_row(row.row, builder.typed_indexes(row.indexes, { "bar" => Type::Integer.new }))

      assert_equal 3.3, attributes["foo"].value
      assert_equal 4, attributes["bar"].value
    end

    test "building with types that override the builder's" do
      builder = AttributeSet::Builder.new({ "foo" => Type::Float.new }, AttributeSet.new(IndexedRow::Mutable[{}]), ["foo"])
      row = builder.row_from_hash("foo" => "3.3")
      attributes = builder.with_types("foo" => Type::Integer.new).build_from_indexed_row(row)

      assert_equal 3, attributes["foo"].value
      assert_equal 3.3, builder.build_from_indexed_row(row)["foo"].value
    end

    test "with_types returns the builder if it has none of the attributes" do
      builder = AttributeSet::Builder.new({ "foo" => Type::Float.new }, AttributeSet.new(IndexedRow::Mutable[{}]), ["foo"])

      assert_same builder, builder.with_types("bar" => Type::Integer.new)
    end

    test "[] returns a null object" do
      builder = AttributeSet::Builder.new({ "foo" => Type::Float.new }, AttributeSet.new(IndexedRow::Mutable[{}]), ["foo"])
      attributes = builder.build_from_indexed_row(builder.row_from_hash("foo" => "3.3"))

      assert_equal "3.3", attributes["foo"].value_before_type_cast
      assert_nil attributes["bar"].value_before_type_cast
      assert_equal "bar", attributes["bar"].name
    end

    test "duping creates a new hash, but does not dup the attributes" do
      builder = AttributeSet::Builder.new({ "foo" => Type::Integer.new, "bar" => Type::String.new }, AttributeSet.new(IndexedRow::Mutable[{}]), ["foo", "bar"])
      attributes = builder.build_from_indexed_row(builder.row_from_hash("foo" => 1, "bar" => "foo"))

      # Ensure the type cast value is cached
      attributes["foo"].value
      attributes["bar"].value

      duped = attributes.dup
      duped.write_from_database("foo", 2)
      duped["bar"].value << "bar"

      assert_equal 1, attributes["foo"].value
      assert_equal 2, duped["foo"].value
      assert_equal "foobar", attributes["bar"].value
      assert_equal "foobar", duped["bar"].value
    end

    test "deep_duping creates a new hash and dups each attribute" do
      builder = AttributeSet::Builder.new({ "foo" => Type::Integer.new, "bar" => Type::String.new }, AttributeSet.new(IndexedRow::Mutable[{}]), ["foo", "bar"])
      attributes = builder.build_from_indexed_row(builder.row_from_hash("foo" => 1, "bar" => "foo"))

      # Ensure the type cast value is cached
      attributes["foo"].value
      attributes["bar"].value

      duped = attributes.deep_dup
      duped.write_from_database("foo", 2)
      duped["bar"].value << "bar"

      assert_equal 1, attributes["foo"].value
      assert_equal 2, duped["foo"].value
      assert_equal "foo", attributes["bar"].value
      assert_equal "foobar", duped["bar"].value
    end

    test "freezing cloned set does not freeze original" do
      attributes = AttributeSet.new(IndexedRow::Mutable[{}])
      clone = attributes.clone

      clone.freeze

      assert_predicate clone, :frozen?
      assert_not_predicate attributes, :frozen?
    end

    test "cloning accepts freeze option" do
      attributes = AttributeSet.new({})

      assert_not_predicate attributes.clone(freeze: false), :frozen?
    end

    test "to_hash returns a hash of the type cast values" do
      builder = AttributeSet::Builder.new({ "foo" => Type::Integer.new, "bar" => Type::Float.new }, AttributeSet.new(IndexedRow::Mutable[{}]), ["foo", "bar"])
      attributes = builder.build_from_indexed_row(builder.row_from_hash("foo" => "1.1", "bar" => "2.2"))

      assert_equal({ "foo" => 1, "bar" => 2.2 }, attributes.to_hash)
      assert_equal({ "foo" => 1, "bar" => 2.2 }, attributes.to_h)
    end

    test "to_hash maintains order" do
      builder = AttributeSet::Builder.new({ "foo" => Type::Integer.new, "bar" => Type::Float.new }, AttributeSet.new(IndexedRow::Mutable[{}]), ["foo", "bar"])
      attributes = builder.build_from_indexed_row(builder.row_from_hash("foo" => "2.2", "bar" => "3.3"))

      attributes["bar"]
      hash = attributes.to_h

      assert_equal [["foo", 2], ["bar", 3.3]], hash.to_a
    end

    test "values_before_type_cast" do
      builder = AttributeSet::Builder.new({ "foo" => Type::Integer.new, "bar" => Type::Integer.new }, AttributeSet.new(IndexedRow::Mutable[{}]), ["foo", "bar"])
      attributes = builder.build_from_indexed_row(builder.row_from_hash("foo" => "1.1", "bar" => "2.2"))

      assert_equal({ "foo" => "1.1", "bar" => "2.2" }, attributes.values_before_type_cast)
    end

    test "known columns are built with uninitialized attributes" do
      attributes = attributes_with_uninitialized_key
      assert_predicate attributes["foo"], :initialized?
      assert_not_predicate attributes["bar"], :initialized?
    end

    test "uninitialized attributes are not included in the attributes hash" do
      attributes = attributes_with_uninitialized_key
      assert_equal({ "foo" => 1 }, attributes.to_hash)
    end

    test "keys does not build the attributes of a database row" do
      builder = AttributeSet::Builder.new({ foo: Type::Integer.new, bar: Type::Integer.new }, AttributeSet.new(IndexedRow::Mutable[{}]), [:foo, :bar])
      attributes = builder.build_from_database(foo: "1", bar: "2")

      assert_not_called(Attribute, :from_database) do
        assert_equal [:foo, :bar], attributes.keys
      end
    end

    test "keys follow the attribute layout, then extra columns of the database row" do
      builder = AttributeSet::Builder.new(
        { foo: Type::Integer.new, bar: Type::Integer.new, baz: Type::Integer.new },
        AttributeSet.new(IndexedRow::Mutable[{ baz: Attribute.from_user(:baz, 3, Type::Integer.new) }]),
        [:foo, :bar, :baz]
      )
      attributes = builder.build_from_database(extra: "1", bar: "2")

      assert_equal [:baz, :bar, :extra], attributes.keys
      assert_equal attributes.to_hash.keys, attributes.keys
    end

    test "keys skips attributes of a database row that are marked as uninitialized" do
      builder = AttributeSet::Builder.new({ foo: Type::Integer.new, bar: Type::Integer.new }, AttributeSet.new(IndexedRow::Mutable[{}]), [:foo, :bar])
      attributes = builder.build_from_database(foo: "1", bar: "2")
      attributes[:foo] = Attribute.uninitialized(:foo, Type::Integer.new)

      assert_equal [:bar], attributes.keys
    end

    test "uninitialized attributes are not included in keys" do
      attributes = attributes_with_uninitialized_key
      assert_equal ["foo"], attributes.keys
    end

    test "uninitialized attributes return false for key?" do
      attributes = attributes_with_uninitialized_key
      assert attributes.key?("foo")
      assert_not attributes.key?("bar")
    end

    test "unknown attributes return false for key?" do
      attributes = attributes_with_uninitialized_key
      assert_not attributes.key?("wibble")
    end

    test "fetch_value returns the value for the given initialized attribute" do
      builder = AttributeSet::Builder.new({ "foo" => Type::Integer.new, "bar" => Type::Float.new }, AttributeSet.new(IndexedRow::Mutable[{}]), ["foo", "bar"])
      attributes = builder.build_from_indexed_row(builder.row_from_hash("foo" => "1.1", "bar" => "2.2"))

      assert_equal 1, attributes.fetch_value("foo")
      assert_equal 2.2, attributes.fetch_value("bar")
    end

    test "fetch_value returns nil for unknown attributes" do
      attributes = attributes_with_uninitialized_key
      assert_nil attributes.fetch_value("wibble") { "hello" }
    end

    test "fetch_value returns nil for unknown attributes when types has a default" do
      types = Hash.new(Type::Value.new)
      builder = AttributeSet::Builder.new(types, AttributeSet.new(IndexedRow::Mutable[{}]), types.keys)
      attributes = builder.build_from_indexed_row(builder.row_from_hash({}))

      assert_nil attributes.fetch_value("wibble") { "hello" }
    end

    test "fetch_value uses the given block for uninitialized attributes" do
      attributes = attributes_with_uninitialized_key
      value = attributes.fetch_value("bar") { |n| n.to_s + "!" }
      assert_equal "bar!", value
    end

    test "fetch_value returns nil for uninitialized attributes if no block is given" do
      attributes = attributes_with_uninitialized_key
      assert_nil attributes.fetch_value("bar")
    end

    test "fetch_value! returns the value for initialized and unknown attributes" do
      attributes = attributes_with_uninitialized_key

      assert_equal 1, attributes.fetch_value!("foo")
      assert_nil attributes.fetch_value!("wibble")
    end

    test "fetch_value! raises for uninitialized attributes" do
      attributes = attributes_with_uninitialized_key

      error = assert_raises(ActiveModel::MissingAttributeError) do
        attributes.fetch_value!("bar")
      end
      assert_equal "uninitialized attribute", error.message
      assert_empty error.backtrace
    end

    test "the primary_key is always initialized" do
      defaults = { "foo" => Attribute.from_user("foo", nil, nil) }
      builder = AttributeSet::Builder.new({ "foo" => Type::Integer.new }, AttributeSet.new(IndexedRow::Mutable[defaults]), ["foo"])
      attributes = builder.build_from_indexed_row(builder.row_from_hash({}))

      assert attributes.key?("foo")
      assert_equal ["foo"], attributes.keys
      assert_predicate attributes["foo"], :initialized?
    end

    class MyType < ::ActiveModel::Type::Value
      def cast(value)
        return if value.nil?
        value + " from user"
      end

      def deserialize(value)
        return if value.nil?
        value + " from database"
      end
    end

    test "write_from_database sets the attribute with database typecasting" do
      builder = AttributeSet::Builder.new({ "foo" => MyType.new }, AttributeSet.new(IndexedRow::Mutable[{}]), ["foo"])
      attributes = builder.build_from_indexed_row(builder.row_from_hash({}))

      assert_nil attributes.fetch_value("foo")

      attributes.write_from_database("foo", "value")

      assert_equal "value from database", attributes.fetch_value("foo")
    end

    test "write_from_user sets the attribute with user typecasting" do
      builder = AttributeSet::Builder.new({ "foo" => MyType.new }, AttributeSet.new(IndexedRow::Mutable[{}]), ["foo"])
      attributes = builder.build_from_indexed_row(builder.row_from_hash({}))

      assert_nil attributes.fetch_value("foo")

      attributes.write_from_user("foo", "value")

      assert_equal "value from user", attributes.fetch_value("foo")
    end

    class MySerializedType < ::ActiveModel::Type::Value
      def serialize(value)
        value + " serialized"
      end
    end

    test "values_for_database" do
      builder = AttributeSet::Builder.new({ "foo" => MySerializedType.new }, AttributeSet.new(IndexedRow::Mutable[{}]), ["foo"])
      attributes = builder.build_from_indexed_row(builder.row_from_hash({}))

      attributes.write_from_user("foo", "value")

      assert_equal({ "foo" => "value serialized" }, attributes.values_for_database)
    end

    test "freezing doesn't prevent the set from materializing" do
      builder = AttributeSet::Builder.new({ "foo" => Type::String.new }, AttributeSet.new(IndexedRow::Mutable[{}]), ["foo"])
      attributes = builder.build_from_indexed_row(builder.row_from_hash("foo" => "1"))

      attributes.freeze
      assert_equal({ "foo" => "1" }, attributes.to_hash)
    end

    test "marshalling dump/load materialized attribute hash" do
      attributes = LazyAttributeHash.new({ "foo" => Type::String.new }, { "foo" => "1" }, {}, AttributeSet.new(IndexedRow::Mutable[{}]))
      attributes = AttributeSet.new(attributes)

      data = Marshal.dump(attributes)
      attributes = Marshal.load(data)
      assert_equal({ "foo" => "1" }, attributes.to_hash)
    end

    test "#accessed_attributes returns only attributes which have been read" do
      builder = AttributeSet::Builder.new({ "foo" => Type::Value.new, "bar" => Type::Value.new }, AttributeSet.new(IndexedRow::Mutable[{}]), ["foo", "bar"])
      attributes = builder.build_from_indexed_row(builder.row_from_hash("foo" => "1", "bar" => "2"))

      assert_equal [], attributes.accessed

      attributes.fetch_value("foo")

      assert_equal ["foo"], attributes.accessed
    end

    test "#accessed returns attributes which have been read as nil" do
      builder = AttributeSet::Builder.new({ "foo" => Type::Value.new, "bar" => Type::Value.new }, AttributeSet.new(IndexedRow::Mutable[{}]), ["foo", "bar"])
      attributes = builder.build_from_indexed_row(builder.row_from_hash("foo" => nil, "bar" => nil))

      assert_nil attributes.fetch_value("foo")

      assert_equal ["foo"], attributes.accessed
    end

    test "#map returns a new attribute set with the changes applied" do
      builder = AttributeSet::Builder.new({ "foo" => Type::Integer.new, "bar" => Type::Integer.new }, AttributeSet.new(IndexedRow::Mutable[{}]), ["foo", "bar"])
      attributes = builder.build_from_indexed_row(builder.row_from_hash("foo" => "1", "bar" => "2"))
      new_attributes = attributes.map do |attr|
        attr.with_cast_value(attr.value + 1)
      end

      assert_equal 2, new_attributes.fetch_value("foo")
      assert_equal 3, new_attributes.fetch_value("bar")
    end

    test "comparison for equality is correctly implemented" do
      builder = AttributeSet::Builder.new({ "foo" => Type::Integer.new, "bar" => Type::Integer.new }, AttributeSet.new(IndexedRow::Mutable[{}]), ["foo", "bar"])
      attributes = builder.build_from_indexed_row(builder.row_from_hash("foo" => "1", "bar" => "2"))
      attributes2 = builder.build_from_indexed_row(builder.row_from_hash("foo" => "1", "bar" => "2"))
      attributes3 = builder.build_from_indexed_row(builder.row_from_hash("foo" => "2", "bar" => "2"))
      attributes4 = attributes.deep_dup

      assert_equal attributes, attributes2
      assert_not_equal attributes2, attributes3
      assert_equal attributes, attributes4
      assert_equal attributes4, attributes
    end

    test "==(other) is safe to use with any instance" do
      attribute_set = AttributeSet.new(IndexedRow::Mutable[{}])

      assert_false attribute_set == nil
      assert_false attribute_set == 1
      assert_true attribute_set == attribute_set
    end

    # Loads "" as +nil+, but doesn't save a +nil+ as "".
    class BlankToNilType < ::ActiveModel::Type::Value
      def deserialize(value) = (value unless value == "")
      def serialize(value) = value.nil? ? "none" : value
      def changed_in_place?(old_value, new_value) = old_value != serialize(new_value)
    end

    # Calls +pause+ before it casts a value from the row.
    class PausingType < ::ActiveModel::Type::String
      attr_writer :pause

      def deserialize(value)
        @pause&.call
        super
      end
    end

    class CustomMutableType < ::ActiveModel::Type::Value
      def serialize(value)
        return if value.nil?
        JSON.dump(value)
      end

      def deserialize(value)
        return if value.nil?
        JSON.parse(value)
      end

      def changed_in_place?(old_value, new_value)
        deserialize(old_value) != new_value
      end
    end

    test "custom type is mutable" do
      type = CustomMutableType.new()
      builder = AttributeSet::Builder.new({ "foo" => type }, AttributeSet.new(IndexedRow::Mutable[{}]), ["foo"])
      attribute_set = builder.build_from_indexed_row(builder.row_from_hash("foo" => "[]"))

      # Ensure the type cast value is cached
      attribute_set["foo"].value

      dup = attribute_set.deep_dup
      dup["foo"].value << "2"
      assert_not_equal attribute_set["foo"].value, dup["foo"].value
    end

    test "read_only returns a frozen set with frozen attributes" do
      attributes = AttributeSet.new(IndexedRow::Mutable[
        "foo" => Attribute.from_database("foo", "bar", Type::String.new),
        "baz" => Attribute.from_database("baz", "1", Type::Integer.new)
      ])
      read_only = attributes.read_only

      assert_predicate read_only, :frozen?
      assert_predicate read_only.attributes, :frozen?
      assert_predicate read_only["foo"], :frozen?
      assert_predicate read_only["foo"].value, :frozen?
      assert_equal({ "foo" => "bar", "baz" => 1 }, read_only.to_hash)
      assert_equal ["foo", "baz"], read_only.keys
      assert_not read_only.key?("missing")
    end

    test "read_only rejects uninitialized attributes" do
      attributes = AttributeSet.new(IndexedRow::Mutable["foo" => Attribute.uninitialized("foo", Type::String.new)])
      assert_raises(ArgumentError) { attributes.read_only }
    end

    test "read only set can't be mutated but writable returns a mutable copy" do
      read_only = AttributeSet.new(IndexedRow::Mutable["foo" => Attribute.from_database("foo", "bar", Type::String.new)]).read_only

      assert_not_respond_to read_only, :[]=
      writable = read_only.writable
      writable["foo"] = Attribute.from_database("foo", "changed", Type::String.new)

      assert_equal "changed", writable["foo"].value
      assert_equal "bar", read_only["foo"].value
    end

    test "read only set deep_dup and map stay read only" do
      read_only = AttributeSet.new(IndexedRow::Mutable["foo" => Attribute.from_database("foo", "bar", Type::String.new)]).read_only

      assert_predicate read_only.deep_dup, :frozen?
      assert_equal read_only, read_only.deep_dup
      assert_predicate read_only.map { |attr| attr.with_value_from_user("x") }, :frozen?
    end

    class RactorTest < ActiveModel::TestCase
      include ActiveSupport::Testing::Isolation
      include ActiveSupport::Testing::RactorsAssertions

      test "keys on a Ractor" do
        builder = AttributeSet::Builder.new({ foo: Type::Integer.new, bar: Type::Integer.new }, AttributeSet.new(IndexedRow::Mutable[{}]), [:foo, :bar])
        assert_ractor_make_shareable builder

        assert_equal [:foo], on_ractor(builder) { |set_builder| set_builder.build_from_database(foo: "1").keys }
      end

      test "keys of a shareable set on a Ractor" do
        builder = AttributeSet::Builder.new({ foo: Type::Integer.new, bar: Type::Integer.new }, AttributeSet.new(IndexedRow::Mutable[{}]), [:foo, :bar])
        attributes = builder.build_from_database(foo: "1")
        assert_ractor_make_shareable attributes

        assert_equal [:foo], on_ractor(attributes) { |set| set.keys }
      end

      test "dirty checks on a Ractor" do
        defaults = AttributeSet.new(IndexedRow::Mutable[
          "foo" => Attribute.from_database("foo", "1", Type::Integer.new),
          "bar" => Attribute.from_database("bar", nil, Type::String.new).with_user_default("draft")
        ])
        builder = AttributeSet::Builder.new(defaults.cast_types, defaults, ["foo"])
        attributes = builder.build_from_initialize
        attributes.write_from_user("foo", 2)
        assert_ractor_make_shareable builder
        assert_ractor_make_shareable attributes

        changes = { "foo" => [1, 2], "bar" => [nil, "draft"] }
        assert_equal changes, on_ractor(attributes) { |set| AttributeMutationTracker.new(set).changes.to_hash }
        assert_equal({ "foo" => 1, "bar" => "draft" }, on_ractor(builder) do |set_builder|
          set_builder.build_from_initialize.forgetting_assignments.to_hash
        end)
      end
    end

    private
      def strings_builder(*names, types: {})
        types = names.index_with { |name| types[name] || Type::String.new }
        AttributeSet::Builder.new(types, AttributeSet.new(IndexedRow::Mutable[{}]), [])
      end

      def build_strings(values, names: values.keys, types: {})
        builder = strings_builder(*names, types: types)
        builder.build_from_indexed_row(builder.row_from_hash(values))
      end

      def defaults_builder(attributes, default_keys: attributes.keys)
        defaults = AttributeSet.new(IndexedRow::Mutable[attributes])
        AttributeSet::Builder.new(defaults.cast_types, defaults, default_keys)
      end

      # Runs +work+ in another thread, and the block while that's paused at the
      # first call to the lambda it's passed. Returns the results of both.
      def while_paused(work)
        paused, resume = Queue.new, Queue.new
        pause = -> do
          next if paused.closed?

          paused.push(true).close
          resume.pop(timeout: 5) || raise("the thread did not resume")
        end

        thread = Thread.new { work.call(pause) }
        begin
          assert paused.pop(timeout: 5), "the thread did not pause"
          result = yield
        ensure
          resume << true
          thread.join
        end
        [thread.value, result]
      end

      # Runs the block while +build+, in another thread, has built an attribute
      # from the row but hasn't stored it yet. Returns the block's result.
      def while_building_attribute(build, &block)
        from_database = Attribute.method(:from_database)
        work = ->(pause) do
          Attribute.stub(:from_database, ->(*args) { from_database.call(*args).tap { pause.call } }) { build.call }
        end
        while_paused(work, &block).last
      end

      # The names of the attributes +set+ has built.
      def built_attributes(set)
        set.instance_variable_get(:@attributes).to_a.compact.map(&:name)
      end

      def attributes_with_uninitialized_key
        builder = AttributeSet::Builder.new({ "foo" => Type::Integer.new, "bar" => Type::Float.new }, AttributeSet.new(IndexedRow::Mutable[{}]), ["foo", "bar"])
        builder.build_from_indexed_row(builder.row_from_hash("foo" => "1.1"))
      end
  end
end
