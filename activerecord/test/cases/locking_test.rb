# frozen_string_literal: true

require "cases/helper"
require "models/person"
require "models/job"
require "models/reader"
require "models/ship"
require "models/legacy_thing"
require "models/personal_legacy_thing"
require "models/reference"
require "models/string_key_object"
require "models/car"
require "models/bulb"
require "models/engine"
require "models/wheel"
require "models/treasure"
require "models/frog"

class LockWithoutDefault < ActiveRecord::Base; end

class LockWithCustomColumnWithoutDefault < ActiveRecord::Base
  self.table_name = :lock_without_defaults_cust
  column_defaults # to test @column_defaults caching.
  self.locking_column = :custom_lock_version
end

class ReadonlyNameShip < Ship
  attr_readonly :name
end

class PersonWithAliasedLockVersion < ActiveRecord::Base
  self.table_name = :people
  alias_attribute :aliased_lock_version, :lock_version
end

class PersonWithLockVersionQueryConstraints < ActiveRecord::Base
  self.table_name = :people
  query_constraints :first_name, :lock_version
end

class PersonWithLockVersionInCompositePrimaryKey < ActiveRecord::Base
  self.table_name = :people
  self.primary_key = [:first_name, :lock_version]
end

class PersonWithLockVersionDefaultScope < ActiveRecord::Base
  self.table_name = :people
  default_scope -> { where(lock_version: 0) }, all_queries: true
end

class OptimisticLockingTest < ActiveRecord::TestCase
  fixtures :people, :legacy_things, :references, :string_key_objects, :peoples_treasures

  def test_quote_value_passed_lock_col
    p1 = Person.find(1)
    assert_equal 0, p1.lock_version

    p1.first_name = "anika2"
    p1.save!

    assert_equal 1, p1.lock_version
  end

  def test_update_all_with_lock_column_set_through_an_alias
    person = PersonWithAliasedLockVersion.create!(first_name: "aliased")
    assert_equal 0, person.lock_version

    # Setting the locking column through an alias must not also auto-increment
    # it: two assignments to the same column would silently drop the value on
    # SQLite/MySQL and raise on PostgreSQL.
    affected = PersonWithAliasedLockVersion.where(id: person.id).update_all(aliased_lock_version: 10)

    assert_equal 1, affected
    assert_equal 10, person.reload.lock_version
  end

  def test_non_integer_lock_existing
    s1 = StringKeyObject.find("record1")
    s2 = StringKeyObject.find("record1")
    assert_equal 0, s1.lock_version
    assert_equal 0, s2.lock_version

    s1.name = "updated record"
    s1.save!
    assert_equal 1, s1.lock_version
    assert_equal 0, s2.lock_version

    s2.name = "doubly updated record"
    assert_raise(ActiveRecord::StaleObjectError) { s2.save! }
  end

  def test_non_integer_lock_destroy
    s1 = StringKeyObject.find("record1")
    s2 = StringKeyObject.find("record1")
    assert_equal 0, s1.lock_version
    assert_equal 0, s2.lock_version

    s1.name = "updated record"
    s1.save!
    assert_equal 1, s1.lock_version
    assert_equal 0, s2.lock_version
    assert_raise(ActiveRecord::StaleObjectError) { s2.destroy }

    assert s1.destroy
    assert_true s1.frozen?
    assert_predicate s1, :destroyed?
    assert_raises(ActiveRecord::RecordNotFound) { StringKeyObject.find("record1") }
  end

  def test_lock_existing
    p1 = Person.find(1)
    p2 = Person.find(1)
    assert_equal 0, p1.lock_version
    assert_equal 0, p2.lock_version

    p1.first_name = "stu"
    p1.save!
    assert_equal 1, p1.lock_version
    assert_equal 0, p2.lock_version

    p2.first_name = "sue"
    assert_raise(ActiveRecord::StaleObjectError) { p2.save! }
  end

  # See Lighthouse ticket #1966
  def test_lock_destroy
    p1 = Person.find(1)
    p2 = Person.find(1)
    assert_equal 0, p1.lock_version
    assert_equal 0, p2.lock_version

    p1.first_name = "stu"
    p1.save!
    assert_equal 1, p1.lock_version
    assert_equal 0, p2.lock_version

    assert_raises(ActiveRecord::StaleObjectError) { p2.destroy }

    assert p1.destroy
    assert_true p1.frozen?
    assert_predicate p1, :destroyed?
    assert_raises(ActiveRecord::RecordNotFound) { Person.find(1) }
  end

  def test_lock_repeating
    p1 = Person.find(1)
    p2 = Person.find(1)
    assert_equal 0, p1.lock_version
    assert_equal 0, p2.lock_version

    p1.first_name = "stu"
    p1.save!
    assert_equal 1, p1.lock_version
    assert_equal 0, p2.lock_version

    p2.first_name = "sue"
    assert_raise(ActiveRecord::StaleObjectError) { p2.save! }
    p2.first_name = "sue2"
    assert_raise(ActiveRecord::StaleObjectError) { p2.save! }
  end

  def test_lock_new
    p1 = Person.new(first_name: "anika")
    assert_equal 0, p1.lock_version

    p1.first_name = "anika2"
    p1.save!
    p2 = Person.find(p1.id)
    assert_equal 0, p1.lock_version
    assert_equal 0, p2.lock_version

    p1.first_name = "anika3"
    p1.save!
    assert_equal 1, p1.lock_version
    assert_equal 0, p2.lock_version

    p2.first_name = "sue"
    assert_raise(ActiveRecord::StaleObjectError) { p2.save! }
  end

  def test_lock_exception_record
    p1 = Person.new(first_name: "mira")
    assert_equal 0, p1.lock_version

    p1.first_name = "mira2"
    p1.save!
    p2 = Person.find(p1.id)
    assert_equal 0, p1.lock_version
    assert_equal 0, p2.lock_version

    p1.first_name = "mira3"
    p1.save!

    p2.first_name = "sue"
    error = assert_raise(ActiveRecord::StaleObjectError) { p2.save! }
    assert_same error.record, p2
  end

  def test_dup_resets_lock_version_after_checking_changes
    person = Person.find(1)
    person.update!(first_name: "anika2")
    assert_not_predicate person, :changed?

    copy = person.dup
    assert_equal 0, copy.lock_version
    assert_not_includes copy.changed, "lock_version"
    assert_equal 1, person.lock_version
  end

  def test_dup_keeps_lock_version_change_of_original
    person = Person.find(1)
    person.lock_version = 5
    assert_predicate person, :changed?

    person.dup
    assert_equal [0, 5], person.lock_version_change
  end

  def test_lock_new_when_explicitly_passing_nil
    p1 = Person.new(first_name: "anika", lock_version: nil)
    p1.save!
    assert_equal 0, p1.lock_version
  end

  def test_lock_new_when_explicitly_passing_value
    p1 = Person.new(first_name: "Douglas Adams", lock_version: 42)
    p1.save!
    assert_equal 42, p1.lock_version
  end

  def test_touch_existing_lock
    p1 = Person.find(1)
    assert_equal 0, p1.lock_version

    p1.touch

    assert_equal 1, p1.lock_version
    assert_not_predicate p1, :changed?, "Changes should have been cleared"
    assert_predicate p1, :saved_changes?
    assert_equal ["lock_version", "updated_at"], p1.saved_changes.keys.sort
  end

  def test_touch_stale_object
    person = Person.create!(first_name: "Mehmet Emin")
    stale_person = Person.find(person.id)
    person.update_attribute(:gender, "M")

    assert_raises(ActiveRecord::StaleObjectError) do
      stale_person.touch
    end

    assert_not_predicate stale_person, :saved_changes?
  end

  def test_preserve_lock_version_on_touch_skips_lock_version_bump
    p1 = Person.find(1)
    original_lock_version = p1.lock_version

    travel 1.second do
      ActiveRecord::Locking::Optimistic.preserve_lock_version_on_touch do
        p1.touch
      end
    end

    assert_equal original_lock_version, p1.lock_version
    assert_equal original_lock_version, Person.find(1).lock_version
    assert_equal ["updated_at"], p1.saved_changes.keys
  end

  def test_preserve_lock_version_on_touch_does_not_raise_on_stale_object
    person = Person.create!(first_name: "Mehmet Emin")
    stale_person = Person.find(person.id)
    person.update!(gender: "M")

    assert_nothing_raised do
      ActiveRecord::Locking::Optimistic.preserve_lock_version_on_touch do
        stale_person.touch
      end
    end
  end

  def test_preserve_lock_version_on_touch_only_affects_block_scope
    p1 = Person.find(1)
    ActiveRecord::Locking::Optimistic.preserve_lock_version_on_touch { p1.touch }
    p1.touch

    assert_equal 1, p1.lock_version
  end

  def test_preserve_lock_version_on_touch_is_discarded_with_a_rolled_back_deferred_touch
    p1 = Person.find(1)

    Person.transaction do
      ActiveRecord::Locking::Optimistic.preserve_lock_version_on_touch { p1.touch_later }
      raise ActiveRecord::Rollback
    end
    p1.touch

    assert_equal 1, p1.reload.lock_version
  end

  def test_preserve_lock_version_on_touch_in_a_rolled_back_savepoint_does_not_affect_the_outer_deferred_touch
    p1 = Person.find(1)

    Person.transaction do
      p1.touch_later
      Person.transaction(requires_new: true) do
        ActiveRecord::Locking::Optimistic.preserve_lock_version_on_touch { p1.touch_later }
        raise ActiveRecord::Rollback
      end
    end

    assert_equal 1, p1.reload.lock_version
  end

  def test_preserve_lock_version_on_touch_of_the_outer_deferred_touch_survives_a_savepoint_rollback
    p1 = Person.find(1)

    Person.transaction do
      ActiveRecord::Locking::Optimistic.preserve_lock_version_on_touch { p1.touch_later }
      Person.transaction(requires_new: true) do
        ActiveRecord::Locking::Optimistic.preserve_lock_version_on_touch { p1.touch_later }
        raise ActiveRecord::Rollback
      end
    end

    assert_equal 0, p1.reload.lock_version
  end

  def test_update_with_dirty_primary_key
    assert_raises(ActiveRecord::RecordNotUnique) do
      person = Person.find(1)
      person.id = 2
      person.save!
    end

    person = Person.find(1)
    person.id = 42
    person.save!

    assert Person.find(42)
    assert_raises(ActiveRecord::RecordNotFound) do
      Person.find(1)
    end
  end

  def test_delete_with_dirty_primary_key
    person = Person.find(1)
    person.id = 2
    person.delete

    assert Person.find(2)
    assert_raises(ActiveRecord::RecordNotFound) do
      Person.find(1)
    end
  end

  def test_destroy_with_dirty_primary_key
    person = Person.find(1)
    person.id = 2
    person.destroy

    assert Person.find(2)
    assert_raises(ActiveRecord::RecordNotFound) do
      Person.find(1)
    end
  end

  def test_explicit_update_lock_column_raise_error
    person = Person.find(1)

    assert_raises(ActiveRecord::StaleObjectError) do
      person.first_name = "Douglas Adams"
      person.lock_version = 42

      assert_predicate person, :lock_version_changed?

      person.save
    end
  end

  def test_lock_column_name_existing
    t1 = LegacyThing.find(1)
    t2 = LegacyThing.find(1)
    assert_equal 0, t1.version
    assert_equal 0, t2.version

    t1.tps_report_number = 700
    t1.save!
    assert_equal 1, t1.version
    assert_equal 0, t2.version

    t2.tps_report_number = 800
    assert_raise(ActiveRecord::StaleObjectError) { t2.save! }
  end

  def test_lock_column_is_mass_assignable
    p1 = Person.create(first_name: "bianca")
    assert_equal 0, p1.lock_version
    assert_equal p1.lock_version, Person.new(p1.attributes).lock_version

    p1.first_name = "bianca2"
    p1.save!
    assert_equal 1, p1.lock_version
    assert_equal p1.lock_version, Person.new(p1.attributes).lock_version
  end

  def test_lock_without_default_sets_version_to_zero
    t1 = LockWithoutDefault.new

    assert_equal 0, t1.lock_version
    assert_nil t1.lock_version_before_type_cast

    t1.save!
    t1.reload

    assert_equal 0, t1.lock_version
    assert_equal 0, t1.lock_version_before_type_cast
  end

  def test_touch_existing_lock_without_default_should_work_with_null_in_the_database
    ActiveRecord::Base.lease_connection.execute("INSERT INTO lock_without_defaults(title) VALUES('title1')")
    t1 = LockWithoutDefault.last

    assert_equal 0, t1.lock_version
    assert_nil t1.lock_version_before_type_cast

    t1.touch

    assert_equal 1, t1.lock_version
    assert_not_predicate t1, :changed?
    assert_predicate t1, :saved_changes?
    assert_equal ["lock_version", "updated_at"], t1.saved_changes.keys.sort
  end

  def test_update_lock_version_to_nil_without_validation_or_constraint_raises_error
    t1 = LockWithoutDefault.create!(title: "title1")
    assert_raises(RuntimeError, match: locking_column_nil_error_message) { t1.update(lock_version: nil) }
    assert_raises(RuntimeError, match: locking_column_nil_error_message) { t1.update!(lock_version: nil) }
  end

  def test_update_lock_version_to_nil_without_validation_raises
    person = Person.find(1)
    assert_raises(RuntimeError, match: locking_column_nil_error_message) { person.update(lock_version: nil) }
    assert_raises(RuntimeError, match: locking_column_nil_error_message) { person.update!(lock_version: nil) }
  end

  def test_update_lock_version_to_nil_with_validation_does_not_raise_runtime_lock_version_error
    person = LockVersionValidatedPerson.find(1)
    assert_nothing_raised { person.update(lock_version: nil) }

    assert_equal ["is not a number"], person.errors[:lock_version]
  end

  def test_update_bang_lock_version_to_nil_with_validation_does_not_raise_runtime_lock_version_error
    error = assert_raises(ActiveRecord::RecordInvalid) do
      LockVersionValidatedPerson.find(1).update!(lock_version: nil)
    end

    assert_equal ["is not a number"], error.record.errors[:lock_version]
  end

  def test_touch_stale_object_with_lock_without_default
    t1 = LockWithoutDefault.create!(title: "title1")
    stale_object = LockWithoutDefault.find(t1.id)

    t1.update!(title: "title2")

    assert_raises(ActiveRecord::StaleObjectError) do
      stale_object.touch
    end

    assert_not_predicate stale_object, :saved_changes?
  end

  def test_lock_without_default_should_work_with_null_in_the_database
    ActiveRecord::Base.lease_connection.execute("INSERT INTO lock_without_defaults(title) VALUES('title1')")
    t1 = LockWithoutDefault.last
    t2 = LockWithoutDefault.find(t1.id)

    assert_equal 0, t1.lock_version
    assert_nil t1.lock_version_before_type_cast
    assert_equal 0, t2.lock_version
    assert_nil t2.lock_version_before_type_cast

    t1.title = "new title1"
    t2.title = "new title2"

    assert_nothing_raised { t1.save! }
    assert_equal 1, t1.lock_version
    assert_equal "new title1", t1.title

    assert_raise(ActiveRecord::StaleObjectError) { t2.save! }
    assert_equal 0, t2.lock_version
    assert_equal "new title2", t2.title
  end

  def test_update_with_lock_version_without_default_should_work_on_dirty_value_before_type_cast
    ActiveRecord::Base.lease_connection.execute("INSERT INTO lock_without_defaults(title) VALUES('title1')")
    t1 = LockWithoutDefault.last

    assert_equal 0, t1.lock_version
    assert_nil t1.lock_version_before_type_cast

    t1.lock_version = t1.lock_version

    assert_equal 0, t1.lock_version
    assert_equal 0, t1.lock_version_before_type_cast

    assert_nothing_raised { t1.update!(title: "new title1") }
    assert_equal 1, t1.lock_version
    assert_equal "new title1", t1.title
  end

  def test_destroy_with_lock_version_without_default_should_work_on_dirty_value_before_type_cast
    ActiveRecord::Base.lease_connection.execute("INSERT INTO lock_without_defaults(title) VALUES('title1')")
    t1 = LockWithoutDefault.last

    assert_equal 0, t1.lock_version
    assert_nil t1.lock_version_before_type_cast

    t1.lock_version = t1.lock_version

    assert_equal 0, t1.lock_version
    assert_equal 0, t1.lock_version_before_type_cast

    assert_nothing_raised { t1.destroy! }
    assert_predicate t1, :destroyed?
  end

  def test_lock_without_default_queries_count
    t1 = LockWithoutDefault.create(title: "title1")

    assert_equal "title1", t1.title
    assert_equal 0, t1.lock_version

    assert_queries_count(3) { t1.update(title: "title2") }

    t1.reload
    assert_equal "title2", t1.title
    assert_equal 1, t1.lock_version

    t2 = LockWithoutDefault.new(title: "title1")

    assert_queries_count(3) { t2.save! }

    t2.reload
    assert_equal "title1", t2.title
    assert_equal 0, t2.lock_version
  end

  def test_lock_with_custom_column_without_default_sets_version_to_zero
    t1 = LockWithCustomColumnWithoutDefault.new

    assert_equal 0, t1.custom_lock_version
    assert_nil t1.custom_lock_version_before_type_cast

    t1.save!
    t1.reload

    assert_equal 0, t1.custom_lock_version
    assert_equal 0, t1.custom_lock_version_before_type_cast
  end

  def test_lock_with_custom_column_without_default_should_work_with_null_in_the_database
    ActiveRecord::Base.lease_connection.execute("INSERT INTO lock_without_defaults_cust(title) VALUES('title1')")

    t1 = LockWithCustomColumnWithoutDefault.last
    t2 = LockWithCustomColumnWithoutDefault.find(t1.id)

    assert_equal 0, t1.custom_lock_version
    assert_nil t1.custom_lock_version_before_type_cast
    assert_equal 0, t2.custom_lock_version
    assert_nil t2.custom_lock_version_before_type_cast

    t1.title = "new title1"
    t2.title = "new title2"

    assert_nothing_raised { t1.save! }
    assert_equal 1, t1.custom_lock_version
    assert_equal "new title1", t1.title

    assert_raise(ActiveRecord::StaleObjectError) { t2.save! }
    assert_equal 0, t2.custom_lock_version
    assert_equal "new title2", t2.title
  end

  def test_lock_with_custom_column_without_default_queries_count
    t1 = LockWithCustomColumnWithoutDefault.create(title: "title1")

    assert_equal "title1", t1.title
    assert_equal 0, t1.custom_lock_version

    assert_queries_count(3) { t1.update(title: "title2") }

    t1.reload
    assert_equal "title2", t1.title
    assert_equal 1, t1.custom_lock_version

    t2 = LockWithCustomColumnWithoutDefault.new(title: "title1")

    assert_queries_count(3) { t2.save! }

    t2.reload
    assert_equal "title1", t2.title
    assert_equal 0, t2.custom_lock_version
  end

  def test_readonly_attributes
    assert_equal [ "name" ], ReadonlyNameShip.readonly_attributes

    s = ReadonlyNameShip.create(name: "unchangeable name")
    s.reload
    assert_equal "unchangeable name", s.name

    assert_raises(ActiveRecord::ReadonlyAttributeError) do
      s.update(name: "changed name")
    end
    s.reload
    assert_equal "unchangeable name", s.name
  end

  def test_quote_table_name_reserved_word_references
    ref = references(:michael_magician)
    ref.favorite = !ref.favorite
    assert ref.save
  end

  # Useful for partial updates, don't only update the lock_version if there
  # is nothing else being updated.
  def test_update_without_attributes_does_not_only_update_lock_version
    assert_nothing_raised do
      p1 = Person.create!(first_name: "anika")
      lock_version = p1.lock_version
      p1.save
      p1.reload
      assert_equal lock_version, p1.lock_version
    end
  end

  def test_counter_cache_with_touch_and_lock_version
    car = Car.create!

    assert_equal 0, car.wheels_count
    assert_equal 0, car.lock_version

    previously_updated_at = car.updated_at
    previously_wheels_owned_at = car.wheels_owned_at
    travel(1.second) do
      Wheel.create!(wheelable: car)
    end

    assert_equal 1, car.reload.wheels_count
    assert_equal 1, car.lock_version
    assert_operator previously_updated_at, :<, car.updated_at
    assert_operator previously_wheels_owned_at, :<, car.wheels_owned_at

    previously_updated_at = car.updated_at
    previously_wheels_owned_at = car.wheels_owned_at
    travel(2.second) do
      car.wheels.first.update(size: 42)
    end

    assert_equal 1, car.reload.wheels_count
    assert_equal 2, car.lock_version
    assert_operator previously_updated_at, :<, car.updated_at
    assert_operator previously_wheels_owned_at, :<, car.wheels_owned_at

    previously_updated_at = car.updated_at
    previously_wheels_owned_at = car.wheels_owned_at
    travel(3.second) do
      car.wheels.first.destroy!
    end

    assert_equal 0, car.reload.wheels_count
    assert_equal 3, car.lock_version
    assert_operator previously_updated_at, :<, car.updated_at
    assert_operator previously_wheels_owned_at, :<, car.wheels_owned_at

    car.wheels << Wheel.create!
    assert_equal 1, car.wheels_count
    assert_equal 4, car.lock_version
    assert_not car.lock_version_changed?
    assert_nothing_raised { car.update(name: "herbie") }
  end

  def test_increment_bang_with_stale_lock_version_still_increments_counter
    first = Person.find(people(:michael).id)
    second = Person.find(people(:michael).id)

    first.increment!(:followers_count)
    second.increment!(:followers_count)

    assert_equal 3, Person.find(first.id).followers_count
    assert_equal second.lock_version + 1, Person.find(first.id).lock_version
    assert_raises(ActiveRecord::StaleObjectError) do
      second.update!(first_name: "stale")
    end
  end

  def test_decrement_bang_with_stale_lock_version_still_decrements_counter
    first = Person.find(people(:michael).id)
    second = Person.find(people(:michael).id)

    first.decrement!(:followers_count)
    second.decrement!(:followers_count)

    assert_equal(-1, Person.find(first.id).followers_count)
    assert_equal second.lock_version + 1, Person.find(first.id).lock_version
    assert_raises(ActiveRecord::StaleObjectError) do
      second.update!(first_name: "stale")
    end
  end

  def test_increment_bang_keeps_lock_version_from_query_constraints
    target = PersonWithLockVersionQueryConstraints.create!(first_name: "tenant", lock_version: 0)
    other = PersonWithLockVersionQueryConstraints.create!(first_name: "tenant", lock_version: 5)

    target.increment!(:followers_count)

    assert_equal 1, Person.find(target.id).followers_count
    assert_equal 0, Person.find(other.id).followers_count
  end

  def test_decrement_bang_keeps_lock_version_from_query_constraints
    target = PersonWithLockVersionQueryConstraints.create!(first_name: "tenant", lock_version: 0)
    other = PersonWithLockVersionQueryConstraints.create!(first_name: "tenant", lock_version: 5)

    target.decrement!(:followers_count)

    assert_equal(-1, Person.find(target.id).followers_count)
    assert_equal 0, Person.find(other.id).followers_count
  end

  def test_increment_bang_keeps_lock_version_from_composite_primary_key
    target = PersonWithLockVersionInCompositePrimaryKey.create!(first_name: "tenant", lock_version: 0)
    PersonWithLockVersionInCompositePrimaryKey.create!(first_name: "tenant", lock_version: 5)

    target.increment!(:followers_count)

    assert_equal [1, 0], Person.where(first_name: "tenant").order(:lock_version).pluck(:followers_count)
  end

  def test_decrement_bang_keeps_lock_version_from_composite_primary_key
    target = PersonWithLockVersionInCompositePrimaryKey.create!(first_name: "tenant", lock_version: 0)
    PersonWithLockVersionInCompositePrimaryKey.create!(first_name: "tenant", lock_version: 5)

    target.decrement!(:followers_count)

    assert_equal [-1, 0], Person.where(first_name: "tenant").order(:lock_version).pluck(:followers_count)
  end

  def test_increment_bang_keeps_all_queries_default_scope_on_lock_version
    person = PersonWithLockVersionDefaultScope.unscoped.create!(first_name: "outside", lock_version: 1)

    person.increment!(:followers_count)

    assert_equal 0, Person.find(person.id).followers_count
    assert_equal 1, Person.find(person.id).lock_version
  end

  def test_decrement_bang_keeps_all_queries_default_scope_on_lock_version
    person = PersonWithLockVersionDefaultScope.unscoped.create!(first_name: "outside", lock_version: 1)

    person.decrement!(:followers_count)

    assert_equal 0, Person.find(person.id).followers_count
    assert_equal 1, Person.find(person.id).lock_version
  end

  def test_increment_bang_does_not_advance_in_memory_lock_version_when_no_rows_are_updated
    person = PersonWithLockVersionDefaultScope.unscoped.create!(first_name: "outside", lock_version: 1)

    person.increment!(:followers_count)

    assert_equal 1, person.lock_version
    assert_not_predicate person, :lock_version_changed?
  end

  def test_increment_bang_does_not_advance_in_memory_lock_version_when_query_constraints_do_not_match
    person = PersonWithLockVersionQueryConstraints.create!(first_name: "tenant", lock_version: 0)
    PersonWithLockVersionQueryConstraints.where(id: person.id).update_all(lock_version: 5)

    person.increment!(:followers_count)

    assert_equal 0, person.lock_version
    assert_equal 0, Person.find(person.id).followers_count
    assert_equal 5, Person.find(person.id).lock_version
  end

  def test_increment_bang_advances_in_memory_lock_version_when_the_row_is_updated
    person = Person.find(people(:michael).id)
    assert_equal 0, person.lock_version

    person.increment!(:followers_count)

    assert_equal 1, person.lock_version
    assert_not_predicate person, :lock_version_changed?
    assert_equal 1, Person.find(person.id).lock_version
  end

  def test_polymorphic_destroy_with_dependencies_and_lock_version
    car = Car.create!

    assert_difference "car.wheels.count"  do
      car.wheels.create
    end
    assert_difference "car.wheels.count", -1  do
      car.reload.destroy
    end
    assert_predicate car, :destroyed?
  end

  def test_removing_has_and_belongs_to_many_associations_upon_destroy
    p = RichPerson.create! first_name: "Jon"
    p.treasures.create!
    assert_not_empty p.treasures
    p.destroy
    assert_empty p.treasures
    assert_empty RichPerson.lease_connection.select_all("SELECT * FROM peoples_treasures WHERE rich_person_id = 1")
  end

  def test_yaml_dumping_with_lock_column
    t1 = LockWithoutDefault.new
    payload = YAML.dump(t1)
    t2 = YAML.unsafe_load(payload)

    assert_equal t1.attributes, t2.attributes
  end

  private
    def locking_column_nil_error_message
      <<-MSG.squish
        For optimistic locking, locking_column ('lock_version') can't be nil.
        Are you missing a default value or validation on 'lock_version'?
      MSG
    end
end

class OptimisticLockingWithSchemaChangeTest < ActiveRecord::TestCase
  fixtures :people, :legacy_things, :references

  # need to disable transactional tests, because otherwise the sqlite3
  # adapter (at least) chokes when we try and change the schema in the middle
  # of a test (see test_increment_counter_*).
  self.use_transactional_tests = false

  { lock_version: Person, custom_lock_version: LegacyThing }.each do |name, model|
    define_method("test_increment_counter_updates_#{name}") do
      counter_test model, 1 do |id|
        model.increment_counter :test_count, id
      end
    end

    define_method("test_decrement_counter_updates_#{name}") do
      counter_test model, -1 do |id|
        model.decrement_counter :test_count, id
      end
    end

    define_method("test_update_counters_updates_#{name}") do
      counter_test model, 1 do |id|
        model.update_counters id, test_count: 1
      end
    end
  end

  # See Lighthouse ticket #1966
  def test_destroy_dependents
    # Establish dependent relationship between Person and PersonalLegacyThing
    add_counter_column_to(Person, "personal_legacy_things_count")
    PersonalLegacyThing.reset_column_information

    # Make sure that counter incrementing doesn't cause problems
    p1 = Person.new(first_name: "fjord")
    p1.save!
    t = PersonalLegacyThing.new(person: p1)
    t.save!
    p1.reload
    assert_equal 1, p1.personal_legacy_things_count
    assert p1.destroy
    assert_true p1.frozen?
    assert_raises(ActiveRecord::RecordNotFound) { Person.find(p1.id) }
    assert_raises(ActiveRecord::RecordNotFound) { PersonalLegacyThing.find(t.id) }
  ensure
    remove_counter_column_from(Person, "personal_legacy_things_count")
    PersonalLegacyThing.reset_column_information
  end

  def test_destroy_existing_object_with_locking_column_value_null_in_the_database
    ActiveRecord::Base.lease_connection.execute("INSERT INTO lock_without_defaults(title) VALUES('title1')")
    t1 = LockWithoutDefault.last

    assert_equal 0, t1.lock_version
    assert_nil t1.lock_version_before_type_cast

    t1.destroy

    assert_predicate t1, :destroyed?
  end

  def test_destroy_stale_object
    t1 = LockWithoutDefault.create!(title: "title1")
    stale_object = LockWithoutDefault.find(t1.id)

    t1.update!(title: "title2")

    assert_raises(ActiveRecord::StaleObjectError) do
      stale_object.destroy!
    end

    assert_not_predicate stale_object, :destroyed?
  end

  private
    def add_counter_column_to(model, col = "test_count")
      model.lease_connection.add_column model.table_name, col, :integer, null: false, default: 0
      model.reset_column_information
    end

    def remove_counter_column_from(model, col = :test_count)
      model.lease_connection.remove_column model.table_name, col
      model.reset_column_information
    end

    def counter_test(model, expected_count)
      add_counter_column_to(model)
      object = model.first
      assert_equal 0, object.test_count
      assert_equal 0, object.public_send(model.locking_column)
      yield object.id
      object.reload
      assert_equal expected_count, object.test_count
      assert_equal 1, object.public_send(model.locking_column)
    ensure
      remove_counter_column_from(model)
    end
end

# TODO: test against the generated SQL since testing locking behavior itself
# is so cumbersome. Will deadlock Ruby threads if the underlying db.execute
# blocks, so separate script called by Kernel#system is needed.
# (See exec vs. async_exec in the PostgreSQL adapter.)
class PessimisticLockingTest < ActiveRecord::TestCase
  unless in_memory_db?
    self.use_transactional_tests = false
    fixtures :people, :readers

    def setup
      Person.connection_pool.clear_reloadable_connections!
      # Avoid introspection queries during tests.
      Person.columns; Reader.columns
    end

    # Test typical find.
    def test_typical_find_with_lock
      assert_nothing_raised do
        Person.transaction do
          Person.lock.find(1)
        end
      end
    end

    def test_find_with_lock_strength_symbol
      assert_nothing_raised do
        Person.transaction do
          Person.lock(:update).find(1)
        end
      end
    end

    if current_adapter?(:PostgreSQLAdapter)
      def test_find_with_no_key_update_lock_strength
        assert_match(/FOR NO KEY UPDATE\z/, Person.lock(:no_key_update).to_sql)

        assert_nothing_raised do
          Person.transaction do
            Person.lock(:no_key_update).find(1)
          end
        end
      end

      def test_lock_bang_with_lock_strength_symbol
        person = Person.find 1
        assert_queries_match(/FOR NO KEY UPDATE/) do
          Person.transaction { person.lock!(:no_key_update) }
        end
      end

      def test_with_lock_with_lock_strength_symbol
        person = Person.find 1
        assert_queries_match(/FOR NO KEY UPDATE/) do
          person.with_lock(:no_key_update) { }
        end
      end
    end

    # PostgreSQL protests SELECT ... FOR UPDATE on an outer join.
    unless current_adapter?(:PostgreSQLAdapter)
      # Test locked eager find.
      def test_eager_find_with_lock
        assert_nothing_raised do
          Person.transaction do
            Person.includes(:readers).lock.find(1)
          end
        end
      end
    end

    def test_lock_does_not_raise_when_the_object_is_not_dirty
      person = Person.find 1
      assert_nothing_raised do
        person.lock!
      end
    end

    def test_lock_raises_when_the_record_is_dirty
      person = Person.find 1
      person.first_name = "fooman"
      error = assert_raises(RuntimeError) do
        person.lock!
      end
      assert_match(/Changed attributes: "first_name"/, error.message)
    end

    def test_locking_in_after_save_callback
      assert_nothing_raised do
        frog = ::Frog.create(name: "Old Frog")
        frog.name = "New Frog"
        assert_not_deprecated(ActiveRecord.deprecator) do
          frog.save!
        end
      end
    end

    def test_with_lock_commits_transaction
      person = Person.find 1
      person.with_lock do
        person.first_name = "fooman"
        person.save!
      end
      assert_equal "fooman", person.reload.first_name
    end

    def test_with_lock_rolls_back_transaction
      person = Person.find 1
      old = person.first_name
      person.with_lock do
        person.first_name = "fooman"
        person.save!
        raise "oops"
      end rescue nil
      assert_equal old, person.reload.first_name
    end

    def test_with_lock_configures_transaction
      person = Person.find 1
      Person.transaction do
        outer_transaction = Person.lease_connection.transaction_manager.current_transaction
        assert_true outer_transaction.joinable?
        person.with_lock(requires_new: true, joinable: false) do
          current_transaction = Person.lease_connection.transaction_manager.current_transaction
          assert_not_equal outer_transaction, current_transaction
          assert_false current_transaction.joinable?
        end
      end
    end

    if current_adapter?(:PostgreSQLAdapter)
      def test_lock_sending_custom_lock_statement
        Person.transaction do
          person = Person.find(1)
          assert_queries_match(/LIMIT \$?\d FOR SHARE NOWAIT/) do
            person.lock!("FOR SHARE NOWAIT")
          end
        end
      end

      def test_with_lock_sets_isolation
        person = Person.find 1
        person.with_lock(isolation: :read_uncommitted) do
          current_transaction = Person.lease_connection.transaction_manager.current_transaction
          assert_equal :read_uncommitted, current_transaction.isolation_level
        end
      end

      def test_with_lock_locks_with_no_args
        person = Person.find 1
        assert_queries_match(/LIMIT \$?\d FOR UPDATE/i) do
          person.with_lock do
          end
        end
      end

      def test_with_lock_yields_transaction
        person = Person.find 1
        person.with_lock do |transaction|
          assert_equal Person.current_transaction, transaction
        end
      end
    end

    def test_no_locks_no_wait
      first, second = duel { Person.find 1 }
      assert first.end > second.end
    end

    private
      def duel(&block)
        t0, t1, t2, t3 = nil, nil, nil, nil

        a_wakeup = Concurrent::Event.new
        b_wakeup = Concurrent::Event.new

        a = Thread.new do
          t0 = Time.now
          Person.transaction(joinable: false) do
            yield
            b_wakeup.set
            a_wakeup.wait
          end
          t1 = Time.now
        end

        b = Thread.new do
          b_wakeup.wait
          t2 = Time.now
          Person.transaction(&block)
          a_wakeup.set
          t3 = Time.now
        end

        a.join
        b.join

        assert t1 > t0
        assert t2 > t0
        assert t3 > t2
        [t0.to_f..t1.to_f, t2.to_f..t3.to_f]
      end
  end
end

class PessimisticLockingWhilePreventingWritesTest < ActiveRecord::TestCase
  CUSTOM_LOCK = if current_adapter?(:SQLite3Adapter)
    "FOR UPDATE" # no-op
  else
    "FOR SHARE"
  end

  fixtures :people

  def test_lock_when_not_preventing_writes
    person = Person.last!
    assert_nothing_raised do
      person.lock!
    end
  end

  def test_lock_when_preventing_writes
    person = Person.last!
    ActiveRecord::Base.while_preventing_writes do
      assert_raises(ActiveRecord::ReadOnlyError) do
        person.lock!
      end
    end
  end

  def test_lock_when_not_preventing_writes_nested
    person = Person.last!
    ActiveRecord::Base.while_preventing_writes do
      ActiveRecord::Base.while_preventing_writes(false) do
        assert_nothing_raised do
          person.lock!
        end
      end
    end
  end

  def test_custom_lock_when_preventing_writes
    person = Person.last!
    ActiveRecord::Base.while_preventing_writes do
      assert_raises(ActiveRecord::ReadOnlyError) do
        person.lock!(CUSTOM_LOCK)
      end
    end
  end

  def test_with_lock_when_not_preventing_writes
    person = Person.last!
    assert_nothing_raised do
      person.with_lock do
      end
    end
  end

  def test_with_lock_when_preventing_writes
    person = Person.last!
    ActiveRecord::Base.while_preventing_writes do
      assert_raises(ActiveRecord::ReadOnlyError) do
        person.with_lock do
        end
      end
    end
  end

  def test_with_lock_when_not_preventing_writes_nested
    person = Person.last!
    ActiveRecord::Base.while_preventing_writes do
      ActiveRecord::Base.while_preventing_writes(false) do
        assert_nothing_raised do
          person.with_lock do
          end
        end
      end
    end
  end

  def test_custom_with_lock_when_preventing_writes
    person = Person.last!
    ActiveRecord::Base.while_preventing_writes do
      assert_raises(ActiveRecord::ReadOnlyError) do
        person.with_lock(CUSTOM_LOCK) do
        end
      end
    end
  end

  def test_relation_lock_when_not_preventing_writes
    assert_nothing_raised do
      Person.lock.find_by id: 1
    end
  end

  def test_relation_lock_when_preventing_writes
    ActiveRecord::Base.while_preventing_writes do
      assert_raises(ActiveRecord::ReadOnlyError) do
        Person.lock.find_by id: 1
      end
    end
  end

  def test_relation_lock_when_not_preventing_writes_nested
    ActiveRecord::Base.while_preventing_writes do
      ActiveRecord::Base.while_preventing_writes(false) do
        assert_nothing_raised do
          Person.lock.find_by id: 1
        end
      end
    end
  end

  def test_custom_relation_lock_when_preventing_writes
    ActiveRecord::Base.while_preventing_writes do
      assert_raises(ActiveRecord::ReadOnlyError) do
        Person.lock(CUSTOM_LOCK).find_by id: 1
      end
    end
  end
end

class OptimisticLockingRollbackTest < ActiveRecord::TestCase
  self.use_transactional_tests = false

  def setup
    @person = Person.create!(first_name: "Michael")
  end

  def teardown
    @person.delete
  end

  def test_lock_version_restored_after_full_transaction_rollback
    p = Person.find(@person.id)
    assert_equal 0, p.lock_version

    Person.transaction do
      p.update!(first_name: "rollback-target")
      assert_equal 1, p.lock_version
      raise ActiveRecord::Rollback
    end

    # The transaction rolled back lock_version to 0 in the database. The in-memory
    # record should match, not be left in a stale-but-dirty state that would
    # trigger StaleObjectError on the next save without an explicit reload.
    assert_equal 0, Person.find(@person.id).lock_version
    assert_equal 0, p.lock_version
    assert_false p.will_save_change_to_attribute?(:lock_version)
    assert_nothing_raised do
      p.update!(first_name: "after-rollback")
    end
    assert_equal 1, p.lock_version
    assert_equal "after-rollback", Person.find(@person.id).first_name
  end

  def test_lock_version_restored_after_savepoint_rollback
    p = Person.find(@person.id)
    assert_equal 0, p.lock_version

    Person.transaction do
      Person.transaction(requires_new: true) do
        p.update!(first_name: "savepoint-target")
        assert_equal 1, p.lock_version
        raise ActiveRecord::Rollback
      end

      # The savepoint rolled back lock_version to 0 in the database. The in-memory
      # record should match so the next save inside the surrounding transaction
      # doesn't raise `StaleObjectError` against a row the savepoint just reverted.
      assert_equal 0, Person.find(@person.id).lock_version
      assert_equal 0, p.lock_version
      assert_false p.will_save_change_to_attribute?(:lock_version)
      assert_nothing_raised do
        p.update!(first_name: "after-savepoint-rollback")
      end
      assert_equal 1, p.lock_version
    end

    assert_equal 1, Person.find(@person.id).lock_version
    assert_equal "after-savepoint-rollback", Person.find(@person.id).first_name
  end

  def test_lock_version_restored_after_savepoint_rollback_when_outer_commits
    p = Person.find(@person.id)
    assert_equal 0, p.lock_version

    Person.transaction do
      Person.transaction(requires_new: true) do
        p.update!(first_name: "savepoint-target")
        assert_equal 1, p.lock_version
        raise ActiveRecord::Rollback
      end
    end

    # After the savepoint rolled back and the outer transaction committed without
    # touching the record again, the database row is back to lock_version 0.
    # The in-memory record should match so the next save outside the transaction
    # doesn't raise `StaleObjectError`.
    assert_equal 0, Person.find(@person.id).lock_version
    assert_equal 0, p.lock_version
    assert_false p.will_save_change_to_attribute?(:lock_version)
    assert_nothing_raised do
      p.update!(first_name: "after-tx")
    end
    assert_equal 1, p.lock_version
    assert_equal "after-tx", Person.find(@person.id).first_name
  end

  def test_lock_version_restored_after_rolled_back_increment
    p = Person.find(@person.id)

    Person.transaction do
      p.increment!(:followers_count)
      p.increment!(:followers_count)
      assert_equal 2, p.lock_version
      raise ActiveRecord::Rollback
    end

    assert_equal 0, p.lock_version
    assert_not_predicate p, :changed?
    assert_nothing_raised do
      p.update!(first_name: "after-rollback")
    end
    assert_equal 1, Person.find(@person.id).lock_version
  end

  def test_retrying_rolled_back_increment_does_not_count_twice
    p = Person.find(@person.id)

    Person.transaction do
      p.increment!(:followers_count)
      raise ActiveRecord::Rollback
    end
    p.increment!(:followers_count)

    person = Person.find(@person.id)
    assert_equal 1, person.followers_count
    assert_equal 1, person.lock_version
    assert_equal 1, p.lock_version
  end

  def test_assigned_lock_version_restored_after_rolled_back_increment
    p = Person.find(@person.id)
    p.update!(first_name: "updated")
    p.lock_version = 0

    Person.transaction do
      p.increment!(:followers_count)
      raise ActiveRecord::Rollback
    end

    assert_equal [1, 0], p.lock_version_change
    assert_raises(ActiveRecord::StaleObjectError) { p.update!(first_name: "stale") }
  end

  def test_lock_version_restored_after_savepoint_rollback_of_increment
    p = Person.find(@person.id)

    Person.transaction do
      p.increment!(:followers_count)

      Person.transaction(requires_new: true) do
        p.increment!(:followers_count)
        raise ActiveRecord::Rollback
      end
      assert_equal 1, p.lock_version

      Person.transaction(requires_new: true) do
        p.update!(first_name: "savepoint-target")
        raise ActiveRecord::Rollback
      end
      assert_equal 1, p.lock_version

      assert_nothing_raised do
        p.update!(first_name: "after-savepoint-rollback")
      end
    end

    assert_equal 2, p.lock_version
    assert_equal 2, Person.find(@person.id).lock_version
  end

  def test_lock_version_restored_after_rollback_of_increment_in_released_savepoint
    p = Person.find(@person.id)

    Person.transaction do
      p.increment!(:followers_count)
      Person.transaction(requires_new: true) { p.increment!(:followers_count) }
      assert_equal 2, p.lock_version
      raise ActiveRecord::Rollback
    end

    assert_equal 0, p.lock_version
  end

  def test_lock_version_restored_after_rollback_of_increment_and_save
    [
      -> p { p.increment!(:followers_count); p.update!(first_name: "rollback-target") },
      -> p { p.update!(first_name: "rollback-target"); p.increment!(:followers_count) },
      -> p { p.increment!(:followers_count); p.destroy! },
    ].each do |change|
      p = Person.find(@person.id)

      Person.transaction do
        change.call(p)
        raise ActiveRecord::Rollback
      end

      assert_equal 0, p.lock_version
      assert_nothing_raised do
        Person.transaction do
          p.update!(first_name: "after-rollback")
          raise ActiveRecord::Rollback
        end
      end
    end
  end

  def test_rollback_after_increment_and_delete
    p = Person.find(@person.id)

    assert_nothing_raised do
      Person.transaction do
        p.increment!(:followers_count)
        p.delete
        raise ActiveRecord::Rollback
      end
    end
  end

  def test_lock_version_restored_after_savepoint_rollback_following_outer_save
    changes = [
      -> p { p.update!(first_name: SecureRandom.hex) },
      -> p { p.touch },
      -> p { p.increment!(:followers_count) },
    ]

    changes.product(changes) do |outer, inner|
      p = Person.find(@person.id)
      lock_version = p.lock_version

      Person.transaction do
        outer.call(p)

        2.times do
          Person.transaction(requires_new: true) do
            2.times { inner.call(p) }
            raise ActiveRecord::Rollback
          end
          assert_equal lock_version + 1, p.lock_version
        end

        assert_nothing_raised { p.update!(first_name: SecureRandom.hex) }
      end

      assert_equal lock_version + 2, p.lock_version
      assert_equal lock_version + 2, Person.find(@person.id).lock_version
    end
  end

  def test_lock_version_restored_after_rollback_of_released_and_nested_savepoints
    p = Person.find(@person.id)

    Person.transaction do
      p.update!(first_name: "outer")

      Person.transaction(requires_new: true) do
        p.update!(first_name: "middle")
        Person.transaction(requires_new: true) { p.update!(first_name: "inner") }
        assert_equal 3, p.lock_version
        raise ActiveRecord::Rollback
      end
      assert_equal 1, p.lock_version

      Person.transaction(requires_new: true) { p.update!(first_name: "released") }
      assert_equal 2, p.lock_version
      raise ActiveRecord::Rollback
    end

    assert_equal 0, p.lock_version
    assert_nothing_raised { p.update!(first_name: "after-rollback") }
  end

  def test_assigned_lock_version_restored_after_rolled_back_save
    p = Person.find(@person.id)
    p.update!(first_name: "updated")
    Person.find(@person.id).update!(first_name: "updated by another")
    p.lock_version = 2

    Person.transaction do
      p.update!(first_name: "rollback-target")
      raise ActiveRecord::Rollback
    end

    assert_equal [1, 2], p.lock_version_change
    assert_nothing_raised { p.update!(first_name: "after-rollback") }
  end

  def test_save_in_after_rollback_callback_of_transaction_after_increment
    [
      -> p { p.increment!(:followers_count) },
      -> p { Person.transaction(requires_new: true) { p.increment!(:followers_count) } },
    ].each do |change|
      p = Person.find(@person.id)
      lock_version = p.lock_version

      assert_nothing_raised do
        Person.transaction do |transaction|
          transaction.after_rollback { p.update!(first_name: SecureRandom.hex) }
          change.call(p)
          raise ActiveRecord::Rollback
        end
      end

      assert_equal lock_version + 1, p.lock_version
    end
  end

  def test_lock_version_restored_after_rolled_back_increment_when_callback_raises
    klass = Class.new(Person) do
      def self.name; "Person"; end
      after_rollback { raise "callback error" }
    end
    p = Person.find(@person.id)
    other = klass.create!(first_name: "other")

    assert_raises(RuntimeError, match: "callback error") do
      Person.transaction do
        p.increment!(:followers_count)
        other.touch
        raise ActiveRecord::Rollback
      end
    end

    assert_equal 0, p.lock_version
  ensure
    Person.where(first_name: "other").delete_all
  end

  def test_savepoint_rollback_of_increment_keeps_state_of_outer_save
    p = Person.new(first_name: "outer")

    Person.transaction do
      p.save!

      Person.transaction(requires_new: true) do
        p.increment!(:followers_count)
        raise ActiveRecord::Rollback
      end

      assert_predicate p, :persisted?
      assert_equal 0, p.lock_version
    end
  ensure
    Person.where(first_name: "outer").delete_all
  end

  def test_rollback_after_committed_increment
    p = Person.find(@person.id)
    Person.transaction { p.increment!(:followers_count) }
    p.increment!(:followers_count)

    Person.transaction do
      p.increment!(:followers_count)
      raise ActiveRecord::Rollback
    end

    assert_equal 2, p.lock_version
    assert_nothing_raised { p.update!(first_name: "after-rollback") }
  end

  def test_rollback_of_copied_record_does_not_affect_the_original
    changes = [
      -> p { p.update!(first_name: SecureRandom.hex) },
      -> p { p.increment!(:followers_count) },
    ]

    changes.each do |change|
      p = Person.find(@person.id)
      p.update!(first_name: SecureRandom.hex)
      lock_version = p.lock_version

      copy = p.dup
      copy.save!
      Person.transaction do
        change.call(copy)
        raise ActiveRecord::Rollback
      end

      assert_equal lock_version, p.lock_version
      assert_equal 0, copy.lock_version
      assert_nothing_raised { copy.update!(first_name: "after-rollback") }
    ensure
      copy&.destroy
    end
  end

  def test_lock_version_of_clone_restored_after_rollback
    p = Person.find(@person.id)
    p.update!(first_name: "updated")
    clone = p.clone

    Person.transaction do
      clone.update!(first_name: "rollback-target")
      raise ActiveRecord::Rollback
    end

    assert_equal 1, clone.lock_version
    assert_nothing_raised { clone.update!(first_name: "after-rollback") }
  end

  def test_destroy_twice_in_transaction
    p = Person.create!(first_name: "new")

    Person.transaction do
      p.destroy
      assert_nothing_raised { p.destroy }
    end

    assert_not Person.exists?(p.id)
  end

  def test_lock_version_restored_after_rolled_back_delete
    [
      -> p { p.increment!(:followers_count); p.delete },
      -> p { p.update!(first_name: "updated"); p.delete },
      -> p { p.increment!(:followers_count); p.delete; p.destroy },
    ].each do |change|
      p = Person.find(@person.id)

      Person.transaction do
        change.call(p)
        raise ActiveRecord::Rollback
      end

      assert_equal 0, p.lock_version
      assert_not_predicate p, :destroyed?
    end
  end

  def test_rollback_after_delete_of_frozen_record
    p = Person.find(@person.id)

    assert_nothing_raised do
      Person.transaction do
        p.increment!(:followers_count)
        p.freeze
        p.delete
        raise ActiveRecord::Rollback
      end
    end

    assert_not_predicate p, :destroyed?
    assert_predicate p, :frozen?
  end

  def test_lock_version_restored_after_savepoint_rollback_of_delete_or_destroy
    [:delete, :destroy].each do |method|
      p = Person.find(@person.id)
      lock_version = p.lock_version

      Person.transaction do
        p.update!(first_name: "outer #{method}")

        Person.transaction(requires_new: true) do
          p.update!(first_name: "savepoint #{method}")
          p.public_send(method)
          raise ActiveRecord::Rollback
        end

        assert_equal lock_version + 1, p.lock_version
        assert_nothing_raised { p.update!(first_name: "after #{method}") }
      end
    end
  end

  def test_save_in_after_rollback_callback_of_transaction
    p = Person.find(@person.id)

    assert_nothing_raised do
      Person.transaction do |transaction|
        transaction.after_rollback { p.update!(first_name: "after-rollback") }
        p.update!(first_name: "rollback-target")
        raise ActiveRecord::Rollback
      end
    end

    assert_equal 1, Person.find(@person.id).lock_version
  end

  def test_savepoint_rollback_after_save_and_destroy
    p = Person.find(@person.id)

    Person.transaction do
      p.update!(first_name: "outer-save")

      assert_nothing_raised do
        Person.transaction(requires_new: true) do
          p.destroy!
          raise ActiveRecord::Rollback
        end
      end

      # The savepoint restored the row as the outer save left it.
      assert_equal 1, Person.find(@person.id).lock_version
      assert_equal 1, p.lock_version
    end

    assert_equal "outer-save", Person.find(@person.id).first_name
  end

  def test_full_rollback_after_savepoint_rollback_of_save_and_destroy
    p = Person.find(@person.id)

    Person.transaction do
      p.update!(first_name: "outer-save")

      Person.transaction(requires_new: true) do
        p.update!(first_name: "savepoint-save")
        p.destroy!
        raise ActiveRecord::Rollback
      end

      raise ActiveRecord::Rollback
    end

    assert_not_predicate p, :destroyed?
    assert_not_predicate p, :frozen?
    assert_equal 0, p.lock_version

    p.update!(first_name: "after-rollback")
    assert_equal "after-rollback", Person.find(@person.id).first_name
  end
end
