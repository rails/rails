# frozen_string_literal: true

module ActiveModel
  module SecurePassword
    class BCryptPassword
      # BCrypt hash function can handle maximum 72 bytes, and if we pass
      # password of length more than 72 bytes it ignores extra characters.
      # Hence need to put a restriction on password length.
      MAX_PASSWORD_LENGTH_ALLOWED = 72 # :nodoc:

      def initialize
        # Load bcrypt gem only when has_secure_password is used.
        # This is to avoid Active Model (and by extension the entire framework)
        # being dependent on a binary library.
        require "bcrypt"
      rescue LoadError
        warn "You don't have bcrypt installed in your application. Please add it to your Gemfile and run bundle install."
        raise
      end

      # Hashes the unencrypted password using BCrypt.
      # BCrypt raises on null bytes, so there is no digest for a password with one.
      def hash_password(unencrypted_password)
        ::BCrypt::Password.create(unencrypted_password, cost: cost) unless null_byte?(unencrypted_password)
      end

      # Verifies if the password matches the digest.
      def verify_password(password, digest)
        !null_byte?(password) && ::BCrypt::Password.new(digest).is_password?(password)
      end

      # Generates the salt from the password digest.
      def password_salt(digest)
        ::BCrypt::Password.new(digest).salt
      end

      # Validates the password and adds error to the record in the given attribute.
      # BCrypt has a maximum input size, so we need to validate it.
      def validate(record, attribute)
        password = record.public_send(attribute)
        if password.present?
          record.errors.add(attribute, :password_too_long) if password.bytesize > MAX_PASSWORD_LENGTH_ALLOWED
          record.errors.add(attribute, :invalid) if null_byte?(password)
        end
      end

      # Returns the algorithm name.
      #
      #: () -> Symbol
      def algorithm_name
        :bcrypt
      end

      private
        def null_byte?(password)
          password.to_s.b.include?("\0")
        end

        def cost
          ActiveModel::SecurePassword.min_cost ? ::BCrypt::Engine::MIN_COST : ::BCrypt::Engine.cost
        end
    end
  end
end
