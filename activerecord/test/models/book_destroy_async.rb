# frozen_string_literal: true

class BookDestroyAsync < ActiveRecord::Base
  self.table_name = "books"

  has_many :taggings, as: :taggable, class_name: "Tagging"
  has_many :tags, through: :taggings, dependent: :destroy_async
  has_many :essays, dependent: :destroy_async, class_name: "EssayDestroyAsync", foreign_key: "book_id"
  has_one :content, dependent: :destroy_async

  enum :status, [:proposed, :written, :published]

  def published!
    super
    "do publish work..."
  end
end

# Subclass of BookDestroyAsync with its own destroy_async association.
# Used to test that after_commit callback is not registered multiple times
# when both parent and child classes have destroy_async associations.
class BookDestroyAsyncWithSubscriptions < BookDestroyAsync
  has_many :subscriptions, dependent: :destroy_async, foreign_key: "book_id"
end

class BookDestroyAsyncWithScopedTags < ActiveRecord::Base
  self.table_name = "books"

  has_many :taggings, as: :taggable, class_name: "Tagging"
  has_many :tags, -> { where name: "Der be rum" }, through: :taggings, dependent: :destroy_async
end

class BookDestroyAsyncWithOrderedEssays < ActiveRecord::Base
  self.table_name = "books"

  has_many :essays, -> { order(:name) }, dependent: :destroy_async, class_name: "EssayDestroyAsync", foreign_key: "book_id"
end

class BookDestroyAsyncWithSelectedEssays < ActiveRecord::Base
  self.table_name = "books"

  has_many :essays, -> { select(:id, :book_id, :name) }, dependent: :destroy_async, class_name: "EssayDestroyAsync", foreign_key: "book_id"
end

class BookDestroyAsyncWithLimitedEssays < ActiveRecord::Base
  self.table_name = "books"

  has_many :essays, -> { order(name: :desc).limit(3) }, dependent: :destroy_async, class_name: "EssayDestroyAsync", foreign_key: "book_id"
end
