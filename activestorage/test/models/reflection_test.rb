# frozen_string_literal: true

require "test_helper"

class ActiveStorage::ReflectionTest < ActiveSupport::TestCase
  test "reflecting on a singular attachment" do
    reflection = User.reflect_on_attachment(:avatar)
    assert_equal User, reflection.active_record
    assert_equal :avatar, reflection.name
    assert_equal :has_one_attached, reflection.macro
    assert_equal :purge_later, reflection.options[:dependent]

    reflection = User.reflect_on_attachment(:cover_photo)
    assert_equal :local, reflection.options[:service_name]

    reflection = User.reflect_on_attachment(:avatar_with_variants)
    assert_instance_of Hash, reflection.named_variants

    reflection = User.reflect_on_attachment(:avatar_with_immediate_analysis)
    assert_equal :immediately, reflection.options[:analyze]
  end

  test "attachments added to a parent reach subclasses that defined their own first" do
    parent = Class.new(ActiveRecord::Base) { self.table_name = "users" }
    child = Class.new(parent) { has_one_attached :badge }
    parent.has_one_attached :avatar, dependent: false
    parent.has_many_attached :highlights

    assert_equal %i[ badge avatar highlights ], child.reflect_on_all_attachments.map(&:name)
    assert_equal false, child.reflect_on_attachment(:avatar).options[:dependent]
  end

  test "attachments added to a parent keep the ones a subclass redefined" do
    parent = Class.new(ActiveRecord::Base) { self.table_name = "users" }
    child = Class.new(parent) { has_one_attached :avatar, dependent: false }
    parent.has_one_attached :avatar

    assert_equal child, child.reflect_on_attachment(:avatar).active_record
    assert_equal false, child.reflect_on_attachment(:avatar).options[:dependent]
  end

  test "reflecting on an attachment with a prefix" do
    assert_equal "avatars", PrefixedUser.reflect_on_attachment(:avatar_with_prefix).prefix
    assert_instance_of Proc, PrefixedUser.reflect_on_attachment(:highlights_with_prefix).prefix
    assert_nil User.reflect_on_attachment(:avatar).prefix
  end

  test "reflection on a singular attachment with the same name as an attachment on another model" do
    reflection = Group.reflect_on_attachment(:avatar)
    assert_equal Group, reflection.active_record
  end

  test "reflecting on a collection attachment" do
    reflection = User.reflect_on_attachment(:highlights)
    assert_equal User, reflection.active_record
    assert_equal :highlights, reflection.name
    assert_equal :has_many_attached, reflection.macro
    assert_equal :purge_later, reflection.options[:dependent]

    reflection = User.reflect_on_attachment(:vlogs)
    assert_equal :local, reflection.options[:service_name]

    reflection = User.reflect_on_attachment(:highlights_with_variants)
    assert_instance_of Hash, reflection.named_variants
  end

  test "reflecting on all attachments" do
    reflections = User.reflect_on_all_attachments.sort_by(&:name)
    assert_equal [ User ], reflections.collect(&:active_record).uniq
    assert_equal([
      :avatar,
      :avatar_with_conditional_preprocessed,
      :avatar_with_immediate_analysis,
      :avatar_with_immediate_variants,
      :avatar_with_later_analysis,
      :avatar_with_later_variants,
      :avatar_with_lazy_analysis,
      :avatar_with_lazy_variants,
      :avatar_with_preprocessed,
      :avatar_with_variants,
      :cover_photo,
      :favorites,
      :highlights,
      :highlights_with_conditional_preprocessed,
      :highlights_with_immediate_variants,
      :highlights_with_preprocessed,
      :highlights_with_variants,
      :icon,
      :intro_video,
      :name_pronunciation_audio,
      :resume,
      :resume_with_preprocessing,
      :vlogs
    ], reflections.collect(&:name))
    assert_equal([
      :has_one_attached,
      :has_one_attached,
      :has_one_attached,
      :has_one_attached,
      :has_one_attached,
      :has_one_attached,
      :has_one_attached,
      :has_one_attached,
      :has_one_attached,
      :has_one_attached,
      :has_one_attached,
      :has_many_attached,
      :has_many_attached,
      :has_many_attached,
      :has_many_attached,
      :has_many_attached,
      :has_many_attached,
      :has_one_attached,
      :has_one_attached,
      :has_one_attached,
      :has_one_attached,
      :has_one_attached,
      :has_many_attached
    ], reflections.collect(&:macro))
    assert_equal([
      :purge_later,
      :purge_later,
      :purge_later,
      :purge_later,
      :purge_later,
      :purge_later,
      :purge_later,
      :purge_later,
      :purge_later,
      :purge_later,
      false,
      :purge,
      :purge_later,
      :purge_later,
      :purge_later,
      :purge_later,
      :purge_later,
      :purge,
      :purge_later,
      :purge_later,
      :purge_later,
      :purge_later,
      false
    ], reflections.collect { |reflection| reflection.options[:dependent] })
  end
end
