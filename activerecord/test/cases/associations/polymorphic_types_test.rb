# frozen_string_literal: true

require "cases/helper"
require "models/mapped_type_link"

class PolymorphicTypesTest < ActiveRecord::TestCase
  setup do
    @article = MappedType::Article.create!(subject: "An article")
    @note = MappedType::Note.create!(subject: "A note")
  end

  def stored_types(link)
    MappedTypeLink.lease_connection.select_rows("SELECT subject_type, owner_type FROM mapped_type_links WHERE id = #{link.id}").first
  end

  test "stores the mapped value for the class, as a string or a number" do
    link = MappedTypeLink.create!(subject: @article, owner: @note)

    assert_equal ["article", 1], stored_types(link)
    assert_equal ["note", 2], stored_types(MappedTypeLink.create!(subject: @note, owner: @article))
  end

  test "reads the class name back and loads the record" do
    link = MappedTypeLink.find(MappedTypeLink.create!(subject: @article, owner: @note).id)

    assert_equal "MappedType::Article", link.subject_type
    assert_equal "MappedType::Note", link.owner_type
    assert_equal @article, link.subject
    assert_equal @note, link.owner
  end

  test "queries by record and by class name" do
    link = MappedTypeLink.create!(subject: @article)
    MappedTypeLink.create!(subject: @note)

    assert_equal [link], MappedTypeLink.where(subject: @article).to_a
    assert_equal [link], MappedTypeLink.where(subject_type: "MappedType::Article").to_a
    assert_equal [link], MappedTypeLink.where(subject_type: "article").to_a
  end

  test "has_many as: reads, builds and creates through the mapped value" do
    link = @article.links.create!
    built = @note.links.build

    assert_equal [link], @article.links.reload.to_a
    assert_equal "MappedType::Note", built.subject_type
    assert_equal ["article", nil], stored_types(link)
  end

  test "preloads, eager loads and joins across mapped classes" do
    MappedTypeLink.create!(subject: @article, owner: @note)
    MappedTypeLink.create!(subject: @note, owner: @note)

    links = MappedTypeLink.preload(:subject, :owner).order(:id).to_a
    assert_equal [@article, @note], links.map(&:subject)
    assert_equal [@note, @note], links.map(&:owner)

    assert_equal [@article], MappedType::Article.joins(:links).to_a
    assert_equal [@note], MappedType::Note.eager_load(:links).where.not(mapped_type_links: { id: nil }).to_a
  end

  test "has_many through: a polymorphic source with a source_type" do
    MappedTypeLink.create!(subject: @article, owner: @note)
    MappedTypeLink.create!(subject: @note, owner: @note)

    assert_equal [@article], @note.linked_articles.to_a
    assert_equal [@article], MappedType::Note.where(id: @note.id).preload(:linked_articles).first.linked_articles.to_a
  end

  test "a record of a class the map leaves out is invalid" do
    link = MappedTypeLink.new(subject: MappedType::Unmapped.create!(subject: "Unmapped"))

    assert_not_predicate link, :valid?
    assert_includes link.errors[:subject_type], "is not included in the list"
  end

  test "an optional association may hold nothing" do
    assert_predicate MappedTypeLink.new(subject: @article, owner: nil), :valid?
  end

  test "defines the mapping without scopes or instance methods" do
    assert_equal({ "MappedType::Article" => "article", "MappedType::Note" => "note" }, MappedTypeLink.subject_types)
    assert_equal({ "MappedType::Note" => 1, "MappedType::Article" => 2 }, MappedTypeLink.owner_types)
    assert_not_respond_to MappedTypeLink, :"MappedType::Article"
    assert_not_respond_to MappedTypeLink.new, :"MappedType::Article?"
  end

  test "is a polymorphic association" do
    assert_equal true, MappedTypeLink.reflect_on_association(:subject).polymorphic?
  end
end
