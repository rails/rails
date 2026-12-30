# frozen_string_literal: true

class MappedTypeLink < ActiveRecord::Base
  belongs_to :subject, polymorphic: { "MappedType::Article" => "article", "MappedType::Note" => "note" }
  belongs_to :owner, polymorphic: { "MappedType::Note" => 1, "MappedType::Article" => 2 }, optional: true
end

module MappedType
  class Article < ActiveRecord::Base
    self.table_name = "messages"

    has_many :links, as: :subject, class_name: "MappedTypeLink"
  end

  class Note < ActiveRecord::Base
    self.table_name = "messages"

    has_many :links, as: :subject, class_name: "MappedTypeLink"
    has_many :owned_links, as: :owner, class_name: "MappedTypeLink"
    has_many :linked_articles, through: :owned_links, source: :subject, source_type: "MappedType::Article"
  end

  class Unmapped < ActiveRecord::Base
    self.table_name = "messages"
  end
end
