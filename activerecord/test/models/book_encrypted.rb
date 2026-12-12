# frozen_string_literal: true

class UnencryptedBook < ActiveRecord::Base
  self.table_name = "encrypted_books"
end

class EncryptedBook < ActiveRecord::Base
  self.table_name = "encrypted_books"

  encrypts :name, deterministic: true
end

class EncryptedBookWithUniquenessValidation < ActiveRecord::Base
  self.table_name = "encrypted_books"

  validates :name, uniqueness: true
  encrypts :name, deterministic: true
end

class EncryptedBookWithDowncaseName < ActiveRecord::Base
  self.table_name = "encrypted_books"

  validates :name, uniqueness: true
  encrypts :name, deterministic: true, downcase: true
end

class EncryptedBookNormalizedFirst < ActiveRecord::Base
  self.table_name = "encrypted_books"

  normalizes :name, with: ->(value) { value.to_s.downcase }
  encrypts :name
  normalizes :logo, with: ->(value) { value.to_s.downcase }
  encrypts :logo
end

class EncryptedBookNormalizedSecond < ActiveRecord::Base
  self.table_name = "encrypted_books"

  encrypts :name
  normalizes :name, with: ->(value) { value.to_s.downcase }
  encrypts :logo
  normalizes :logo, with: ->(value) { value.to_s.downcase }
end

class EncryptedBookWithEnumFirst < ActiveRecord::Base
  self.table_name = "encrypted_books"

  enum :format, { paperback: "paperback", hardcover: "hardcover" }
  encrypts :format, deterministic: true
end

class EncryptedBookWithEnumSecond < ActiveRecord::Base
  self.table_name = "encrypted_books"

  encrypts :format, deterministic: true
  enum :format, { paperback: "paperback", hardcover: "hardcover" }
end

class EncryptedBookWithBinaryEnumSecond < ActiveRecord::Base
  self.table_name = "encrypted_books"

  encrypts :logo, deterministic: true
  enum :logo, { paperback: "paperback", hardcover: "hardcover" }
end

class EncryptedBookWithNonDeterministicBinaryEnumSecond < ActiveRecord::Base
  self.table_name = "encrypted_books"

  encrypts :logo
  enum :logo, { paperback: "paperback", hardcover: "hardcover" }
end

class EncryptedBookAttribute < ActiveRecord::Base
  self.table_name = "encrypted_books"

  attribute :name, :date
  encrypts :name
end

class EncryptedBookThatIgnoresCase < ActiveRecord::Base
  self.table_name = "encrypted_books"

  encrypts :name, deterministic: true, ignore_case: true
end

class EncryptedBookWithUnencryptedDataOptedOut < ActiveRecord::Base
  self.table_name = "encrypted_books"

  validates :name, uniqueness: true
  encrypts :name, deterministic: true, support_unencrypted_data: false
end

class EncryptedBookWithUnencryptedDataOptedIn < ActiveRecord::Base
  self.table_name = "encrypted_books"

  validates :name, uniqueness: true
  encrypts :name, deterministic: true, support_unencrypted_data: true
end

class EncryptedBookWithBinary < ActiveRecord::Base
  self.table_name = "encrypted_books"

  encrypts :logo
end

class EncryptedBookWithJson < ActiveRecord::Base
  self.table_name = "encrypted_books"

  encrypts :metadata
end

class EncryptedBookWithSerializedFirstBinary < ActiveRecord::Base
  self.table_name = "encrypted_books"

  serialize :logo, coder: JSON
  encrypts :logo
end

class EncryptedBookWithSerializedSecondBinary < ActiveRecord::Base
  self.table_name = "encrypted_books"

  encrypts :logo
  serialize :logo, coder: JSON
end

class EncryptedBookWithNormalizedName < ActiveRecord::Base
  self.table_name = "encrypted_books"

  normalizes :name, with: ->(value) { value.to_s.strip.downcase }
  encrypts :name, deterministic: true
end

class EncryptedBookWithNormalizedNameReversed < ActiveRecord::Base
  self.table_name = "encrypted_books"

  encrypts :name, deterministic: true
  normalizes :name, with: ->(value) { value.to_s.strip.downcase }
end

class EncryptedBookWithCustomCompressor < ActiveRecord::Base
  module CustomCompressor
    def self.deflate(value)
      "[compressed] #{value}"
    end

    def self.inflate(value)
      value
    end
  end

  self.table_name = "encrypted_books"

  encrypts :name, compressor: CustomCompressor
end
