# frozen_string_literal: true

class MappedTypeEntry < ActiveRecord::Base
  delegated_type :entryable, types: { "Message" => "message", "Comment" => "comment" }
  belongs_to :account
end
