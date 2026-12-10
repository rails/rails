# frozen_string_literal: true

require "openssl"

module ActiveSupport
  module SecurityUtils
    # Constant time string comparison, for fixed length strings.
    #
    # The values compared should be of fixed length, such as strings that have
    # already been processed by HMAC. Raises in case of length mismatch.
    #
    #: (String, String) -> bool
    def fixed_length_secure_compare(a, b)
      OpenSSL.fixed_length_secure_compare(a, b)
    end
    module_function :fixed_length_secure_compare

    # Secure string comparison for strings of variable length.
    #
    # While a timing attack would not be able to discern the content of
    # a secret compared via secure_compare, it is possible to determine
    # the secret length. This should be considered when using secure_compare
    # to compare weak, short secrets to user input.
    #
    #: (String, String) -> bool
    def secure_compare(a, b)
      a.bytesize == b.bytesize && fixed_length_secure_compare(a, b)
    end
    module_function :secure_compare
  end
end
