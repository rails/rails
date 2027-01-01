*   Fix `ActiveModel::Type::ImmutableString` freezing the string it is given.

    Reading or saving an assigned attribute froze the caller's own string, so
    mutating it afterwards raised a `FrozenError`. A copy is now frozen instead.

    ```ruby
    class Person
      include ActiveModel::Attributes

      attribute :name, :immutable_string
    end

    name = +"Alice"
    person = Person.new
    person.name = name
    person.name.frozen? # => true
    name.frozen?
    # Before: true
    # After:  false
    ```

    *Ryuta Kamizono*

*   `ActiveModel::Type::ImmutableString` is now a subclass of
    `ActiveModel::Type::String`, rather than its superclass.

    Immutability is a specialization of a string type, not the other way
    around, so the inheritance ran backwards: a mutable
    `ActiveModel::Type::String` was an `ActiveModel::Type::ImmutableString`,
    and an `ActiveModel::Type::Helpers::Immutable` with it.

    Code that checks for these classes may need updating: an `ImmutableString`
    is now also a `String`, and a `String`, or a subclass of it such as
    `ActiveRecord::Type::Text`, is no longer an `ImmutableString`.

    *Ryuta Kamizono*

*   Fix `accessed_fields` missing attributes that were read as `nil`.

    ```ruby
    Post.create!(title: "Hello") # body is NULL
    post = Post.first
    post.body
    post.accessed_fields
    # Before: []
    # After:  ["body"]
    ```

    *Rafael Mendonça França*

*   Fix `has_json` and `has_delegated_json` attributes serializing their schema.

    Serializing a model with `as_json` or `to_json` wrapped these attributes in
    `"data"` and `"schema"` keys. They now serialize as their JSON data.

    ```ruby
    class Account < ApplicationRecord
      has_json :settings, max_invites: 10
    end

    Account.new.to_json
    # Before: {"id":null,"settings":{"data":{"max_invites":10},"schema":{"max_invites":10}}}
    # After:  {"id":null,"settings":{"max_invites":10}}
    ```

    *Orlando Contreras*

*   Fix `normalizes` added to a parent class later not being re-applied on in-place changes in subclasses that declared their own.

    *Carlos Daniel Pohlod*

*   Fix subclasses missing `attribute_method_prefix`, `attribute_method_suffix` and `attribute_method_affix` patterns added to their parent class later.

    *Carlos Daniel Pohlod*

*   Combine `except_on` given at both the `validates` level and inside a specific
    validator, like `on` already does.

    The inner option replaced the outer one, so `validates :password,
    presence: { except_on: :create }, except_on: :update` still validated in the
    `:update` context.

    *Carlos Daniel Pohlod*

*   Fix numericality `:odd` and `:even` options raising for non-finite values.

    Infinity, NaN, and numeric strings that overflow to infinity, such as
    `"1e400"`, now add the `:odd` or `:even` error instead of raising
    `FloatDomainError`.

    Fixes #59852.

    *Andy Wang*

*   Fix `:integer` attributes silently truncating 64-bit integer strings.

    Strings cast by `ActiveModel::Type::Integer` are cut to `limit * 4` bytes.
    Types without a limit, such as Active Model attributes, used the default
    limit of 4, so a 19-digit value like `"9223372036854775807"` was silently
    truncated to 16 digits. Types without a limit now use a 32-byte window,
    which fits any 64-bit value. Types with an explicit limit are unchanged.

    Fixes #59636.

    *Talaat Magdy*

*   Fix subclasses missing `alias_attribute` aliases added to their parent class later.

    A subclass that held its own copy of the aliases, because it had defined
    an alias of its own or, in Active Record, because its attribute methods
    were generated under an abstract class, did not see aliases added to its
    parent afterwards. `attribute_alias?` returned `false`, and Active Record
    queries such as `where` used the alias as a column name.

    *Kengo Johira*

*   Fix numericality validator on a decimal attribute with implicit scale.

    A value is now validated as it is actually held by the attribute.
    Previously a database-backed `decimal` column without an explicit scale
    (which stores integers) was validated as if no rounding happened:

    ```ruby
    # t.decimal :unscaled_bank_balance, precision: 10

    class NumericData < ActiveRecord::Base
      validates_numericality_of :unscaled_bank_balance, equal_to: 10_000_000.0
    end

    subject = NumericData.new(unscaled_bank_balance: 10_000_000.121)
    subject.unscaled_bank_balance # => 10000000
    subject.valid?                # => false (now true)
    ```

    *Ryuta Kamizono*

*   Check `ActiveModel::Attributes` attribute methods without building the
    attributes hash.

    `respond_to?` for a method that is not defined no longer calls `attributes`.
    A key that an `attributes` override adds, without an attribute or a method,
    no longer makes the model respond to it. Active Record already works this way.

    *Bruno Costanzo*

*   Treat `:except_on` as a callback option in `ActiveModel::Error`.

    Errors from validations using `:except_on` now match `errors.added?` queries
    without that option, and no longer include it in `errors.details`.

    *Andrii Furmanets*

*   Implement `ActiveModel::Type::Binary::Data#as_json`

    Delegates JSON conversion to the underlying binary data value (instead of
    falling back to `Object#as_json` and exposing ivar name).

    *Tiago Cardoso*

*   Fix `normalizes` to run before the underlying type validates an assigned
    value.

    When `normalizes` was combined with another type that rejects invalid
    input (such as an Active Record `enum`), the underlying type's
    `assert_valid_value` ran against the raw, un-normalized value and raised
    before normalization had a chance to run. The normalization is now applied
    first, so a value like `"  Pending  "` is normalized to `"pending"` and
    accepted by the enum.

    *Gabriel Quaresma*

*   Fix `LengthValidator` raising `NoMethodError` when a `:minimum` (or `:is`)
    constraint is given as a proc and the validated value is `nil`.

    The proc was resolved only when the value was present, so for a `nil` value
    it leaked unresolved into the error message and was invoked with the message
    options hash instead of the record. It is now resolved before the error is
    built, producing the expected `"is too short"` message.

    ```ruby
    validates_length_of :title, minimum: ->(record) { record.min_length }
    # title = nil now yields "is too short (minimum is N characters)"
    # instead of raising NoMethodError
    ```

    *Ben Younes*

*   Fix `normalizes` re-applying normalizations on every validation of an
    unpersisted record, and speed up validation of normalized attributes.

    The in-place mutation check re-ran the normalizer on every `valid?` of an
    unpersisted record: wasteful for idempotent normalizers and compounded the
    result for non-idempotent ones. Normalizations are now re-applied only on a
    genuine in-place mutation.

    *Yaroslav Markin*

*   Limit the size of strings `ActiveModel::Type::Integer` will coerce with `to_i`.

    Calling `to_i` on very long strings can take a long time and could be used as
    a DoS vector. Integer casting now only considers the first `_limit * 4` bytes
    of a string (16 bytes for a default 4-byte integer, 32 bytes for an 8-byte
    bigint), which is enough to hold the maximum representable value plus a sign
    or a short slug suffix.

    *Aaron Patterson*, *Jean Boussier*

*   Support proc and symbol for `NumericalityValidator`s `:in` option

    ```ruby
    validates_numericality_of :price, in: ->(o) { 0..o.max_price }
    ```

    or

    ```ruby
    validates_numericality_of :price, in: :price_range

    def price_range
      0..max_price
    end
    ```

    *Thomas Sevestre*

*   Combine `:if`, `:unless`, and `:on` options when specified at both the
    `validates` level and the per-validator level, instead of the per-validator
    options silently replacing the top-level ones.

    Before, `validates :title, presence: { if: :local? }, if: :global?` would
    only check `local?`, ignoring `global?` entirely. Now both conditions must
    pass for the validation to run.

    Fixes #55761.

    *Denis Savchuk*

*   Add `has_json` and `has_delegated_json` to provide schema-enforced access to JSON attributes.

    ```ruby
    class Account < ApplicationRecord
      has_json :settings, restrict_creation_to_admins: true, max_invites: 10, greeting: "Hello!"
      has_delegated_json :flags, beta: false, staff: :boolean
    end

    a = Account.new
    a.settings.restrict_creation_to_admins? # => true
    a.settings.max_invites = "100" # => Set to integer 100
    a.settings = { "restrict_creation_to_admins" => "false", "max_invites" => "500", "greeting" => "goodbye" }
    a.settings.greeting # => "goodbye"
    a.staff # => nil
    a.staff = true
    a.staff? # => true
    ```

    *DHH*

*   Changes `ActiveModel::Validations#read_attribute_for_validation` to return `nil` if the record doesn't
    respond to the attribute instead of raising an error.

    This change allows adding errors to custom attributes with symbol messages.

    ```ruby
    user = User.new # User model has no `address` attribute

    user.errors.add(:address, :invalid)

    user.errors.messages
    ```

    Previously, calling `messages` would raise an error because `address` attribute can't be read.
    Now it returns the localized error message.

    *Lovro Bikić*

*   Add built-in Argon2 support for `has_secure_password`.

    `has_secure_password` now supports Argon2 as a built-in algorithm:

    ```ruby
    class User < ActiveRecord::Base
      has_secure_password algorithm: :argon2
    end
    ```

    To use Argon2, add `gem "argon2", "~> 2.3"` to your Gemfile.

    Argon2 has no password length limit, unlike BCrypt's 72-byte restriction.

    *Justin Bull*, *Guillermo Iguaran*

*   Add ActiveModel::SecurePassword.register_algorithm to register new algorithms for `has_secure_password` by symbol:

    `ActiveModel::SecurePassword.register_algorithm` can be used to register new algorithms:

    ```ruby
    ActiveModel::SecurePassword.register_algorithm :custom_password, CustomPassword
    ```

    ```ruby
    class User < ActiveRecord::Base
      has_secure_password algorithm: :custom_password
    end
    ```

    BCrypt is pre-registered as `:bcrypt` in the algorithms registry.

    *Justin Bull*, *Guillermo Iguaran*

*   `has_secure_password` can support different password hashing algorithms (if defined) using the `:algorithm` option:

    ```ruby
    class CustomPassword
      def hash_password(unencrypted_password)
        CustomHashingLibrary.create(unencrypted_password)
      end

      def verify_password(password, digest)
        CustomHashingLibrary.verify(password, digest)
      end

      def password_salt(digest)
        CustomHashingLibrary.salt(digest)
      end

      def validate(record, attribute)
        # ...
      end

      def algorithm_name
        :custom
      end
    end
    ```

    ```ruby
    class User < ActiveRecord::Base
      has_secure_password algorithm: CustomPassword.new
    end
    ```

    *Justin Bull*, *Lucas Mazza*

*   Allow passing method name or proc to `allow_nil` and `allow_blank`

    ```ruby
    class EnrollmentForm
      include ActiveModel::Validations

      attr_accessor :course

      validates :course,
                inclusion: { in: :open_courses },
                allow_nil: :saving_progress?
    end
    ```

    *Richard Lynch*

*   Add error type support arguments to `ActiveModel::Errors#messages_for` and `ActiveModel::Errors#full_messages_for`

    ```ruby
    person = Person.create()
    person.errors.full_messages_for(:name, :invalid)
    # => ["Name is invalid"]

    person.errors.messages_for(:name, :invalid)
    # => ["is invalid"]
    ```

    *Eugene Bezludny*

*   Make `ActiveModel::Serializers::JSON#from_json` compatible with `#assign_attributes`

    *Sean Doyle*

Please check [8-1-stable](https://github.com/rails/rails/blob/8-1-stable/activemodel/CHANGELOG.md) for previous changes.
