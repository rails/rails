# frozen_string_literal: true

# :markup: rdoc

module ActionMailbox
  # Ingests inbound emails from Mailgun. Requires the following parameters:
  #
  # - +body-mime+: The full RFC 822 message
  # - +timestamp+: The current time according to Mailgun as the number of seconds passed since the UNIX epoch
  # - +token+: A randomly-generated, 50-character string
  # - +signature+: A hexadecimal HMAC-SHA256 of the timestamp concatenated with the token, generated using the Mailgun Signing key
  #
  # Authenticates requests by validating their signatures, and accepts each signed request only once.
  #
  # The ingress remembers the +token+ of every request it accepts for the length of the timestamp window and rejects a
  # later request that carries the same token, as
  # {Mailgun recommends}[https://documentation.mailgun.com/docs/mailgun/user-manual/webhooks/securing-webhooks]. The
  # tokens are held in Rails.cache, so configure a store that every process handling inbound mail shares and that expires
  # entries, such as a Redis or Memcached store; a repeat handled by a process or host that does not share the store is
  # not detected. When the cache cannot record or confirm the token -- it is unavailable, raises, or is the
  # null store -- the request is still accepted, because dropping mail is worse than accepting a repeat.
  #
  # Returns:
  #
  # - <tt>204 No Content</tt> if an inbound email is successfully recorded and enqueued for routing to the appropriate mailbox
  # - <tt>401 Unauthorized</tt> if the request's signature could not be validated, if its timestamp is more than 2 minutes old, or if its token has already been accepted
  # - <tt>404 Not Found</tt> if Action Mailbox is not configured to accept inbound emails from Mailgun
  # - <tt>422 Unprocessable Entity</tt> if the request is missing required parameters
  # - <tt>500 Server Error</tt> if the Mailgun Signing key is missing, or one of the Active Record database,
  #   the Active Storage service, or the Active Job backend is misconfigured or unavailable
  #
  # == Usage
  #
  # 1. Give Action Mailbox your Mailgun Signing key (which you can find under Settings -> Security & Users -> API security in Mailgun)
  #    so it can authenticate requests to the Mailgun ingress.
  #
  #    Use <tt>bin/rails credentials:edit</tt> to add your Signing key to your application's encrypted credentials under
  #    +action_mailbox.mailgun_signing_key+, where Action Mailbox will automatically find it:
  #
  #        action_mailbox:
  #          mailgun_signing_key: ...
  #
  #    Alternatively, provide your Signing key in the +MAILGUN_INGRESS_SIGNING_KEY+ environment variable.
  #
  # 2. Tell Action Mailbox to accept emails from Mailgun:
  #
  #        # config/environments/production.rb
  #        config.action_mailbox.ingress = :mailgun
  #
  # 3. {Configure Mailgun}[https://documentation.mailgun.com/docs/mailgun/user-manual/receive-forward-store/receive-http]
  #    to forward inbound emails to +/rails/action_mailbox/mailgun/inbound_emails/mime+.
  #
  #    If your application lived at <tt>https://example.com</tt>, you would specify the fully-qualified URL
  #    <tt>https://example.com/rails/action_mailbox/mailgun/inbound_emails/mime</tt>.
  class Ingresses::Mailgun::InboundEmailsController < ActionMailbox::BaseController
    before_action :authenticate
    param_encoding :create, "body-mime", Encoding::ASCII_8BIT

    def create
      ActionMailbox::InboundEmail.create_and_extract_message_id! mail
    rescue MalformedEmailError, MalformedRecipientError => error
      logger.error error.message
      head ActionDispatch::Constants::UNPROCESSABLE_CONTENT
    end

    private
      class MalformedEmailError < StandardError
        def initialize(message = "Malformed Mailgun raw email")
          super
        end
      end

      class MalformedRecipientError < StandardError
        def initialize(message = "Malformed Mailgun recipient")
          super
        end
      end

      def mail
        params.require("body-mime").tap do |raw_email|
          raise MalformedEmailError unless raw_email.is_a?(String)

          raw_email.prepend("X-Original-To: ", recipient, "\n") if params.key?(:recipient)
        end
      end

      def recipient
        params.require(:recipient).tap do |recipient|
          raise MalformedRecipientError unless recipient.is_a?(String)
        end
      end

      def authenticate
        head :unauthorized unless authenticated?
      end

      def authenticated?
        if key.present?
          Authenticator.new(
            key:       key,
            timestamp: params.require(:timestamp),
            token:     params.require(:token),
            signature: params.require(:signature)
          ).authenticated?
        else
          raise ArgumentError, <<~MESSAGE.squish
            Missing required Mailgun Signing key. Set action_mailbox.mailgun_signing_key in your application's
            encrypted credentials or provide the MAILGUN_INGRESS_SIGNING_KEY environment variable.
          MESSAGE
        end
      end

      def key
        Rails.app.credentials.dig(:action_mailbox, :mailgun_signing_key) || ENV["MAILGUN_INGRESS_SIGNING_KEY"]
      end

      class Authenticator
        # Allow for 2 minutes of drift between Mailgun time and local server time.
        ALLOWED_CLOCK_DRIFT = 2.minutes

        attr_reader :key, :timestamp, :token, :signature

        def initialize(key:, timestamp:, token:, signature:)
          @key, @timestamp, @token, @signature = key, timestamp.to_s, token, signature
          @parsed_timestamp = Integer(timestamp, exception: false)
        end

        def authenticated?
          signed? && recent? && unseen?
        end

        private
          def signed?
            signature.is_a?(String) && ActiveSupport::SecurityUtils.secure_compare(signature, expected_signature)
          end

          def recent?
            @parsed_timestamp && Time.at(@parsed_timestamp).between?(ALLOWED_CLOCK_DRIFT.ago, ALLOWED_CLOCK_DRIFT.from_now)
          end

          # Record a per-request value under the token so a signed request is accepted only once, as Mailgun recommends.
          # Accept when this request claims the token, when the stored value is this request's own (its write landed but
          # the reply was lost, or the cache client reconnected and retried it), or when the store cannot confirm a prior
          # sighting -- it is unavailable, raises, or is the null store. Dropping mail is worse than
          # accepting a repeat.
          def unseen?
            nonce = SecureRandom.hex
            return true if Rails.cache.write(cache_key, nonce, unless_exist: true, expires_in: ALLOWED_CLOCK_DRIFT * 2)

            stored = Rails.cache.read(cache_key)
            stored.nil? || stored == nonce
          rescue StandardError
            true
          end

          def cache_key
            "action_mailbox/mailgun/inbound_emails/#{token}"
          end

          def expected_signature
            OpenSSL::HMAC.hexdigest OpenSSL::Digest::SHA256.new, key, "#{timestamp}#{token}"
          end
      end
  end
end
