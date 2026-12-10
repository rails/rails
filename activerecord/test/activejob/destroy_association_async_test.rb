# frozen_string_literal: true

require "activejob/helper"

require "models/book_destroy_async"
require "models/essay_destroy_async"
require "models/tag"
require "models/tagging"
require "models/author"
require "models/essay"
require "models/category"
require "models/post"
require "models/content"
require "models/subscription"
require "models/subscriber"
require "models/destroy_async_parent"
require "models/destroy_async_parent_soft_delete"
require "models/dl_keyed_belongs_to"
require "models/dl_keyed_belongs_to_soft_delete"
require "models/dl_keyed_has_one"
require "models/dl_keyed_join"
require "models/dl_keyed_has_many"
require "models/dl_keyed_has_many_through"
require "models/sharded/blog_post_destroy_async"
require "models/sharded/comment_destroy_async"
require "models/sharded/tag"
require "models/sharded/blog_post"
require "models/sharded/blog_post_tag"
require "models/sharded/blog"
require "models/cpk/book_destroy_async"
require "models/cpk/chapter_destroy_async"

class DestroyAssociationAsyncTest < ActiveRecord::TestCase
  include ActiveJob::TestHelper

  class ArrayKeyTarget < ActiveRecord::Base
    self.table_name = "posts"
    serialize :body, coder: YAML, type: Array
  end

  class ArrayKeyOwner < ActiveRecord::Base
    self.table_name = "comments"
    serialize :body, coder: YAML, type: Array
    belongs_to :array_key_target,
      class_name: "DestroyAssociationAsyncTest::ArrayKeyTarget",
      foreign_key: :body,
      primary_key: :body,
      dependent: :destroy_async
  end

  class AliasedKeyPost < ActiveRecord::Base
    self.table_name = "posts"
    alias_attribute :post_key, :author_id
  end

  class RemappedKeyPost < AliasedKeyPost
    alias_attribute :post_key, :id
  end

  class AliasedKeyComment < ActiveRecord::Base
    self.table_name = "comments"
    self.inheritance_column = nil
    belongs_to :keyed_post,
      class_name: "DestroyAssociationAsyncTest::AliasedKeyPost",
      primary_key: :post_key,
      foreign_key: :post_id,
      dependent: :destroy_async
  end

  test "destroying a record destroys the has_many :through records using a job" do
    tag = Tag.create!(name: "Der be treasure")
    tag2 = Tag.create!(name: "Der be rum")
    book = BookDestroyAsync.create!
    book.tags << [tag, tag2]
    book.save!

    assert_enqueued_jobs 1, only: ActiveRecord::DestroyAssociationAsyncJob do
      book.destroy
    end

    assert_difference -> { Tag.count }, -2 do
      perform_enqueued_jobs only: ActiveRecord::DestroyAssociationAsyncJob
    end
  ensure
    Tag.delete_all
    BookDestroyAsync.delete_all
  end

  test "destroying a record destroys has_many :through associated by composite primary key using a job" do
    blog = Sharded::Blog.create!
    blog_post = Sharded::BlogPostDestroyAsync.create!(blog_id: blog.id)

    tag1 = Sharded::Tag.create!(name: "Short Read", blog_id: blog.id)
    tag2 = Sharded::Tag.create!(name: "Science", blog_id: blog.id)

    blog_post.tags << [tag1, tag2]

    blog_post.save!

    assert_enqueued_jobs 1, only: ActiveRecord::DestroyAssociationAsyncJob do
      blog_post.destroy
    end

    sql = capture_sql do
      assert_difference -> { Sharded::Tag.count }, -2 do
        perform_enqueued_jobs only: ActiveRecord::DestroyAssociationAsyncJob
      end
    end

    delete_sqls = sql.select { |sql| sql.start_with?("DELETE") }
    assert_equal 2, delete_sqls.count

    delete_sqls.each do |sql|
      assert_match(/#{Regexp.escape(quote_table_name("sharded_tags.blog_id"))} =/, sql)
    end
  ensure
    Sharded::Tag.delete_all
    Sharded::BlogPostDestroyAsync.delete_all
    Sharded::Blog.delete_all
  end

  test "destroying a scoped has_many through only deletes within the scope deleted" do
    tag = Tag.create!(name: "Der be treasure")
    tag2 = Tag.create!(name: "Der be rum")
    parent = BookDestroyAsyncWithScopedTags.create!
    parent.tags << [tag, tag2]
    parent.save!

    parent.reload # force the association to be reloaded

    parent.destroy

    assert_difference -> { Tag.count }, -1 do
      perform_enqueued_jobs only: ActiveRecord::DestroyAssociationAsyncJob
    end
    assert_raises ActiveRecord::RecordNotFound do
      tag2.reload
    end
    assert tag.reload
  ensure
    Tag.delete_all
    Tagging.delete_all
    BookDestroyAsyncWithScopedTags.delete_all
  end

  test "replacing a has_many :through deletes missing records using a job" do
    tag = Tag.create!(name: "Der be treasure")
    tag2 = Tag.create!(name: "Der be rum")
    book = BookDestroyAsync.create!(tags: [tag, tag2])

    tag3 = Tag.create!(name: "Der be boat")
    book.tags = [tag, tag3]
    book.save!

    assert_difference -> { Tagging.count }, -1 do
      perform_enqueued_jobs only: ActiveRecord::DestroyAssociationAsyncJob
    end

    assert tag.reload
    assert tag2.reload
    assert tag3.reload
    assert book.tags == [tag, tag3]
  ensure
    Tag.delete_all
    Tagging.delete_all
    BookDestroyAsync.delete_all
  end

  test "enqueues the has_many through to be deleted with custom primary key" do
    dl_keyed_has_many = DlKeyedHasManyThrough.create!
    dl_keyed_has_many2 = DlKeyedHasManyThrough.create!
    parent = DestroyAsyncParent.create!
    parent.dl_keyed_has_many_through << [dl_keyed_has_many2, dl_keyed_has_many]
    parent.save!
    parent.destroy

    assert_difference -> { DlKeyedJoin.count }, -2 do
      assert_difference -> { DlKeyedHasManyThrough.count }, -2 do
        perform_enqueued_jobs only: ActiveRecord::DestroyAssociationAsyncJob
      end
    end
  ensure
    DlKeyedHasManyThrough.delete_all
    DestroyAsyncParent.delete_all
    DlKeyedJoin.delete_all
  end

  test "enqueues multiple jobs if count of dependent records to destroy is greater than batch size" do
    ActiveRecord::Base.destroy_association_async_batch_size = 1

    tag = Tag.create!(name: "Der be treasure")
    tag2 = Tag.create!(name: "Der be rum")
    book = BookDestroyAsync.create!
    book.tags << [tag, tag2]
    book.save!

    job_1_args = ->(job_args) { job_args.first[:association_ids] == [tag.id] }
    job_2_args = ->(job_args) { job_args.first[:association_ids] == [tag2.id] }

    assert_enqueued_with(job: ActiveRecord::DestroyAssociationAsyncJob, args: job_1_args) do
      assert_enqueued_with(job: ActiveRecord::DestroyAssociationAsyncJob, args: job_2_args) do
        book.destroy
      end
    end

    assert_difference -> { Tag.count }, -2 do
      perform_enqueued_jobs only: ActiveRecord::DestroyAssociationAsyncJob
    end
  ensure
    Tag.delete_all
    BookDestroyAsync.delete_all
    ActiveRecord::Base.destroy_association_async_batch_size = nil
  end

  test "belongs to" do
    essay = EssayDestroyAsync.create!(name: "Der be treasure")
    book = BookDestroyAsync.create!(name: "Arr, matey!")
    essay.book = book
    essay.save!
    essay.destroy

    assert_difference -> { BookDestroyAsync.count }, -1 do
      perform_enqueued_jobs only: ActiveRecord::DestroyAssociationAsyncJob
    end
  ensure
    EssayDestroyAsync.delete_all
    BookDestroyAsync.delete_all
  end

  test "belongs to destroys a target identified by an Array-valued key" do
    key = ["array", "identity"]
    target = ArrayKeyTarget.create!(title: "Target", body: key)
    other = ArrayKeyTarget.create!(title: "Other", body: ["other", "identity"])
    owner = ArrayKeyOwner.create!(post_id: target.id, array_key_target: target)
    owner.destroy

    assert_difference -> { ArrayKeyTarget.count }, -1 do
      perform_enqueued_jobs only: ActiveRecord::DestroyAssociationAsyncJob
    end
    assert_equal ["other", "identity"], other.reload.body
  ensure
    ArrayKeyOwner.delete_all
    ArrayKeyTarget.delete_all
  end

  test "belongs to falls back to the owner's key for columns the target didn't select" do
    comment_class = Class.new(ActiveRecord::Base) do
      self.table_name = "comments"
      self.inheritance_column = nil

      def self.name; "PartialTargetComment"; end

      belongs_to :post, -> { select(:title) }, dependent: :destroy_async
    end
    post = Post.create!(title: "Partial target", body: "Partial target")
    comment = comment_class.create!(post_id: post.id, body: "Partial target comment")

    job = assert_enqueued_with(job: ActiveRecord::DestroyAssociationAsyncJob) { comment.destroy }

    assert_equal [post.id], job.arguments.first[:association_ids]
  end

  test "belongs to destroys a target whose class remaps the primary key alias" do
    [:assigned, :loaded].each do |target_source|
      post = RemappedKeyPost.create!(author_id: 9_000_811, title: "Aliased key", body: "Aliased key")
      decoy = AliasedKeyPost.create!(author_id: post.id, title: "Decoy", body: "Decoy")
      comment = if target_source == :assigned
        AliasedKeyComment.create!(keyed_post: post, body: "Aliased key comment")
      else
        AliasedKeyComment.create!(post_id: post.author_id, body: "Aliased key comment")
      end

      comment.destroy
      perform_enqueued_jobs only: ActiveRecord::DestroyAssociationAsyncJob

      assert_not AliasedKeyPost.exists?(post.id), "#{target_source} target"
      assert AliasedKeyPost.exists?(decoy.id), "#{target_source} target"
    end
  end

  test "belongs to associated by composite primary key" do
    blog = Sharded::Blog.create!
    blog_post = Sharded::BlogPostDestroyAsync.create!(blog_id: blog.id)
    comment = Sharded::CommentDestroyAsync.create!(body: "Great post! :clap:")

    comment.blog_post = blog_post
    comment.save!

    assert_enqueued_jobs 1, only: ActiveRecord::DestroyAssociationAsyncJob do
      comment.destroy
    end

    sql = capture_sql do
      assert_difference -> { Sharded::BlogPostDestroyAsync.count }, -1 do
        perform_enqueued_jobs only: ActiveRecord::DestroyAssociationAsyncJob
      end
    end

    delete_sqls = sql.select { |sql| sql.start_with?("DELETE") }
    assert_equal 1, delete_sqls.count
    assert_match(/#{Regexp.escape(quote_table_name("sharded_blog_posts.blog_id"))} =/, delete_sqls.first)
  ensure
    Sharded::BlogPostDestroyAsync.delete_all
    Sharded::CommentDestroyAsync.delete_all
    Sharded::Blog.delete_all
  end

  test "enqueues belongs_to to be deleted with custom primary key" do
    belongs = DlKeyedBelongsTo.create!
    parent = DestroyAsyncParent.create!
    belongs.destroy_async_parent = parent
    belongs.save!
    belongs.destroy

    assert_difference -> { DestroyAsyncParent.count }, -1 do
      perform_enqueued_jobs only: ActiveRecord::DestroyAssociationAsyncJob
    end
  ensure
    DlKeyedBelongsTo.delete_all
    DestroyAsyncParent.delete_all
  end

  test "polymorphic belongs_to" do
    writer = Author.create(name: "David")
    essay = EssayDestroyAsync.create!(name: "Der be treasure", writer: writer)

    essay.destroy

    assert_difference -> { Author.count }, -1 do
      perform_enqueued_jobs only: ActiveRecord::DestroyAssociationAsyncJob
    end
  ensure
    EssayDestroyAsync.delete_all
    Author.delete_all
  end

  test "has_one" do
    content = Content.create(title: "hello")
    book = BookDestroyAsync.create!(name: "Arr, matey!")
    book.content = content
    book.save!
    book.destroy

    assert_difference -> { Content.count }, -1 do
      perform_enqueued_jobs only: ActiveRecord::DestroyAssociationAsyncJob
    end
  ensure
    Content.delete_all
    BookDestroyAsync.delete_all
  end

  test "has_one replacement" do
    content = Content.create!(title: "hello")
    book = BookDestroyAsync.create!(name: "Arr, matey!", content: content)

    book.content = Content.new(title: "hi")
    book.save!

    assert_difference -> { Content.count }, -1 do
      perform_enqueued_jobs only: ActiveRecord::DestroyAssociationAsyncJob
    end

    assert_raises ActiveRecord::RecordNotFound do
      content.reload
    end
  ensure
    Content.delete_all
    BookDestroyAsync.delete_all
  end

  test "enqueues has_one to be deleted with custom primary key" do
    child = DlKeyedHasOne.create!
    parent = DestroyAsyncParent.create!
    parent.dl_keyed_has_one = child
    parent.save!
    parent.destroy

    assert_difference -> { DlKeyedHasOne.count }, -1 do
      perform_enqueued_jobs only: ActiveRecord::DestroyAssociationAsyncJob
    end
  ensure
    DlKeyedHasOne.delete_all
    DestroyAsyncParent.delete_all
  end


  test "has_many" do
    essay = EssayDestroyAsync.create!(name: "Der be treasure")
    essay2 = EssayDestroyAsync.create!(name: "Der be rum")
    book = BookDestroyAsync.create!(name: "Arr, matey!")
    book.essays << [essay, essay2]
    book.save!
    book.destroy

    assert_difference -> { EssayDestroyAsync.count }, -2 do
      perform_enqueued_jobs only: ActiveRecord::DestroyAssociationAsyncJob
    end
  ensure
    EssayDestroyAsync.delete_all
    BookDestroyAsync.delete_all
  end

  test "has_many with a selected scope" do
    book1 = BookDestroyAsyncWithSelectedEssays.create!
    _essays = %w[A B].map { |name| book1.essays.create!(name: name) }
    book2 = BookDestroyAsyncWithSelectedEssays.create!
    other = book2.essays.create!(name: "Other")
    book1.destroy

    assert_difference -> { EssayDestroyAsync.count }, -2 do
      perform_enqueued_jobs only: ActiveRecord::DestroyAssociationAsyncJob
    end
    assert EssayDestroyAsync.exists?(other.id)
  end

  test "has_many with an ordered scope" do
    book = BookDestroyAsyncWithOrderedEssays.create!(name: "Arr, matey!")
    book.essays.create!(name: "Der be treasure")

    ActiveRecord.with(error_on_ignored_order: true) do
      book.destroy
    end

    assert_difference -> { EssayDestroyAsync.count }, -1 do
      perform_enqueued_jobs only: ActiveRecord::DestroyAssociationAsyncJob
    end
  ensure
    EssayDestroyAsync.delete_all
    BookDestroyAsyncWithOrderedEssays.delete_all
  end

  test "destroy_async respects the order and limit when batching has_many records" do
    [[1, 3], [2, 2], [nil, 1]].each do |batch_size, expected_jobs|
      book = BookDestroyAsyncWithLimitedEssays.create!
      essays = %w[A B C D E].map { |name| book.essays.create!(name: name) }
      expected_ids = book.essays.ids
      assert_equal essays.last(3).reverse.map(&:id), expected_ids

      BookDestroyAsyncWithLimitedEssays.with(destroy_association_async_batch_size: batch_size) do
        assert_enqueued_jobs(expected_jobs, only: ActiveRecord::DestroyAssociationAsyncJob) { book.destroy! }
      end
      perform_enqueued_jobs only: ActiveRecord::DestroyAssociationAsyncJob

      assert_equal essays.first(2).map(&:id), EssayDestroyAsync.where(id: essays.map(&:id)).order(:id).ids
    end
  end

  test "has_many replacement" do
    essay = EssayDestroyAsync.create!(name: "Der be treasure")
    essay2 = EssayDestroyAsync.create!(name: "Der be rum")
    book = BookDestroyAsync.create!(name: "Arr, matey!", essays: [essay, essay2])

    essay3 = EssayDestroyAsync.create!(name: "Der be boat")
    book.essays = [essay, essay3, EssayDestroyAsync.new(name: "Der be coat")]
    book.save!

    assert_difference -> { EssayDestroyAsync.count }, -1 do
      perform_enqueued_jobs only: ActiveRecord::DestroyAssociationAsyncJob
    end

    assert_raises ActiveRecord::RecordNotFound do
      essay2.reload
    end
    assert essay.reload
    assert essay3.reload
    assert EssayDestroyAsync.find_by!(book_id: book.id, name: "Der be coat")
  ensure
    EssayDestroyAsync.delete_all
    BookDestroyAsync.delete_all
  end

  test "has_many with STI parent class destroys all children class records" do
    book = BookDestroyAsync.create!
    LongEssayDestroyAsync.create!(book: book)
    ShortEssayDestroyAsync.create!(book: book)
    book.destroy

    assert_difference -> { EssayDestroyAsync.count }, -2 do
      perform_enqueued_jobs only: ActiveRecord::DestroyAssociationAsyncJob
    end
  end

  test "enqueues the has_many to be deleted with custom primary key" do
    dl_keyed_has_many = DlKeyedHasMany.new
    parent = DestroyAsyncParent.create!
    parent.dl_keyed_has_many << [dl_keyed_has_many]

    parent.save!
    parent.destroy

    assert_difference -> { DlKeyedHasMany.count }, -1 do
      perform_enqueued_jobs only: ActiveRecord::DestroyAssociationAsyncJob
    end
  ensure
    DlKeyedHasMany.delete_all
    DestroyAsyncParent.delete_all
  end

  test "enqueues the has_many to be deleted with custom primary key on replacement" do
    dl_keyed_has_many = DlKeyedHasMany.new
    parent = DestroyAsyncParent.create!(dl_keyed_has_many: [dl_keyed_has_many])

    parent.dl_keyed_has_many = []
    parent.save!

    assert_difference -> { DlKeyedHasMany.count }, -1 do
      perform_enqueued_jobs only: ActiveRecord::DestroyAssociationAsyncJob
    end

    assert_raises ActiveRecord::RecordNotFound do
      dl_keyed_has_many.reload
    end
  ensure
    DlKeyedHasMany.delete_all
    DestroyAsyncParent.delete_all
  end

  test "has_many replacement enqueues the job without saving the owner" do
    essay = EssayDestroyAsync.create!(name: "Der be treasure")
    essay2 = EssayDestroyAsync.create!(name: "Der be rum")
    book = BookDestroyAsync.create!(essays: [essay, essay2])

    assert_enqueued_jobs 1, only: ActiveRecord::DestroyAssociationAsyncJob do
      book.essays = [essay]
    end

    assert_difference -> { EssayDestroyAsync.count }, -1 do
      perform_enqueued_jobs only: ActiveRecord::DestroyAssociationAsyncJob
    end
    assert_raises(ActiveRecord::RecordNotFound) { essay2.reload }
  ensure
    EssayDestroyAsync.delete_all
    BookDestroyAsync.delete_all
  end

  test "has_one replacement enqueues the job without saving the owner" do
    content = Content.create!(title: "hello")
    book = BookDestroyAsync.create!(content: content)

    assert_enqueued_jobs 1, only: ActiveRecord::DestroyAssociationAsyncJob do
      book.content = Content.new(title: "hi")
    end

    assert_difference -> { Content.count }, -1 do
      perform_enqueued_jobs only: ActiveRecord::DestroyAssociationAsyncJob
    end
    assert_raises(ActiveRecord::RecordNotFound) { content.reload }
  ensure
    Content.delete_all
    BookDestroyAsync.delete_all
  end

  test "deleting records from a has_many destroys them using a job" do
    essay = EssayDestroyAsync.create!(name: "Der be treasure")
    essay2 = EssayDestroyAsync.create!(name: "Der be rum")
    book = BookDestroyAsync.create!(essays: [essay, essay2])

    book.essays.delete(essay2)

    assert_difference -> { EssayDestroyAsync.count }, -1 do
      perform_enqueued_jobs only: ActiveRecord::DestroyAssociationAsyncJob
    end
    assert_raises(ActiveRecord::RecordNotFound) { essay2.reload }
    assert essay.reload
  ensure
    EssayDestroyAsync.delete_all
    BookDestroyAsync.delete_all
  end

  test "replacing a has_many does not enqueue the job when the transaction is rolled back" do
    essay = EssayDestroyAsync.create!(name: "Der be treasure")
    essay2 = EssayDestroyAsync.create!(name: "Der be rum")
    book = BookDestroyAsync.create!(essays: [essay, essay2])

    BookDestroyAsync.transaction do
      book.essays = [essay]
      raise ActiveRecord::Rollback
    end

    assert_no_enqueued_jobs only: ActiveRecord::DestroyAssociationAsyncJob
    assert_equal book.id, essay2.reload.book_id
  ensure
    EssayDestroyAsync.delete_all
    BookDestroyAsync.delete_all
  end

  test "replacing a has_many associated by composite primary key destroys the removed records using a job" do
    book = Cpk::BookDestroyAsync.create!(id: [1, 1])
    chapter1 = book.chapters.create!(id: [1, 1], title: "Chapter 1")
    chapter2 = book.chapters.create!(id: [1, 2], title: "Chapter 2")

    book.chapters = [chapter1]

    assert_difference -> { Cpk::ChapterDestroyAsync.count }, -1 do
      perform_enqueued_jobs only: ActiveRecord::DestroyAssociationAsyncJob
    end
    assert_raises(ActiveRecord::RecordNotFound) { chapter2.reload }
  ensure
    Cpk::ChapterDestroyAsync.delete_all
    Cpk::BookDestroyAsync.delete_all
  end

  test "replacing a has_many enqueues a job per batch" do
    essays = 3.times.map { |i| EssayDestroyAsync.create!(name: "Essay #{i}") }
    book = BookDestroyAsync.create!(essays: essays)

    ActiveRecord::Base.with(destroy_association_async_batch_size: 2) do
      assert_enqueued_jobs 2, only: ActiveRecord::DestroyAssociationAsyncJob do
        book.essays = []
      end
    end

    assert_difference -> { EssayDestroyAsync.count }, -3 do
      perform_enqueued_jobs only: ActiveRecord::DestroyAssociationAsyncJob
    end
  ensure
    EssayDestroyAsync.delete_all
    BookDestroyAsync.delete_all
  end

  test "has_many associated with composite primary key" do
    book = Cpk::BookDestroyAsync.create!(id: [1, 1])
    _chapter1 = book.chapters.create!(id: [1, 1], title: "Chapter 1")
    _chapter2 = book.chapters.create!(id: [1, 2], title: "Chapter 2")

    assert_enqueued_jobs 1, only: ActiveRecord::DestroyAssociationAsyncJob do
      book.destroy
    end

    sql = capture_sql do
      assert_difference -> { Cpk::ChapterDestroyAsync.count }, -2 do
        perform_enqueued_jobs only: ActiveRecord::DestroyAssociationAsyncJob
      end
    end

    delete_sqls = sql.select { |sql| sql.start_with?("DELETE") }
    assert_equal 2, delete_sqls.count

    delete_sqls.each do |sql|
      assert_match(/#{Regexp.escape(quote_table_name("cpk_chapters.author_id"))} =/, sql)
    end
  ensure
    Cpk::ChapterDestroyAsync.delete_all
    Cpk::BookDestroyAsync.delete_all
  end

  test "not enqueue the job if transaction is not committed" do
    dl_keyed_has_many = DlKeyedHasMany.new
    parent = DestroyAsyncParent.create!
    parent.dl_keyed_has_many << [dl_keyed_has_many]

    parent.save!
    assert_no_enqueued_jobs do
      DestroyAsyncParent.transaction do
        parent.destroy
        raise ActiveRecord::Rollback
      end
    end
  ensure
    DlKeyedHasMany.delete_all
    DestroyAsyncParent.delete_all
  end

  test "has many ensures function for parent" do
    tag = Tag.create!(name: "Der be treasure")
    tag2 = Tag.create!(name: "Der be rum")
    parent = DestroyAsyncParentSoftDelete.create!
    parent.tags << [tag, tag2]
    parent.save!

    parent.run_callbacks(:destroy)
    parent.run_callbacks(:commit)

    assert_no_difference -> { Tag.count } do
      assert_raises ActiveRecord::DestroyAssociationAsyncError do
        perform_enqueued_jobs only: ActiveRecord::DestroyAssociationAsyncJob
      end
    end

    parent.destroy
    assert_difference -> { Tag.count }, -2 do
      perform_enqueued_jobs only: ActiveRecord::DestroyAssociationAsyncJob
    end
  ensure
    Tag.delete_all
    DestroyAsyncParentSoftDelete.delete_all
  end

  test "has one ensures function for parent" do
    child = DlKeyedHasOne.create!
    parent = DestroyAsyncParentSoftDelete.create!
    parent.dl_keyed_has_one = child
    parent.save!

    parent.run_callbacks(:destroy)
    parent.run_callbacks(:commit)

    assert_no_difference -> { DlKeyedHasOne.count } do
      assert_raises ActiveRecord::DestroyAssociationAsyncError do
        perform_enqueued_jobs only: ActiveRecord::DestroyAssociationAsyncJob
      end
    end

    parent.destroy
    assert_difference -> { DlKeyedHasOne.count }, -1 do
      perform_enqueued_jobs only: ActiveRecord::DestroyAssociationAsyncJob
    end
  ensure
    DlKeyedHasOne.delete_all
    DestroyAsyncParentSoftDelete.delete_all
  end

  test "enqueues belongs_to to be deleted with ensuring function" do
    belongs = DlKeyedBelongsToSoftDelete.create!
    parent = DestroyAsyncParentSoftDelete.create!
    belongs.destroy_async_parent_soft_delete = parent
    belongs.save!

    belongs.run_callbacks(:destroy)
    belongs.run_callbacks(:commit)

    assert_raises ActiveRecord::DestroyAssociationAsyncError do
      perform_enqueued_jobs only: ActiveRecord::DestroyAssociationAsyncJob
    end

    assert_not parent.reload.deleted?

    belongs.destroy
    perform_enqueued_jobs only: ActiveRecord::DestroyAssociationAsyncJob
    assert_predicate parent.reload, :deleted?
  ensure
    DlKeyedBelongsToSoftDelete.delete_all
    DestroyAsyncParentSoftDelete.delete_all
  end

  test "Don't enqueue with no relations" do
    parent = DestroyAsyncParent.create!
    parent.destroy

    assert_no_enqueued_jobs only: ActiveRecord::DestroyAssociationAsyncJob
  ensure
    DestroyAsyncParent.delete_all
  end

  test "Rollback prevents jobs from being enqueued" do
    tag = Tag.create!(name: "Der be treasure")
    tag2 = Tag.create!(name: "Der be rum")
    book = BookDestroyAsync.create!
    book.tags << [tag, tag2]
    book.save!
    ActiveRecord::Base.transaction do
      book.destroy
      raise ActiveRecord::Rollback
    end
    assert_no_enqueued_jobs only: ActiveRecord::DestroyAssociationAsyncJob
  ensure
    Tag.delete_all
    BookDestroyAsync.delete_all
  end

  test "subclass with destroy_async does not register duplicate after_commit callback" do
    book = BookDestroyAsyncWithSubscriptions.create!(name: "Arr, matey!")
    book.tags.create!(name: "Der be treasure")
    book.subscriptions.create!(subscriber_id: "webster132")
    book.destroy

    assert_enqueued_jobs 2, only: ActiveRecord::DestroyAssociationAsyncJob
  end
end
