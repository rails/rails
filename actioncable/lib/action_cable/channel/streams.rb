# frozen_string_literal: true

module ActionCable
  module Channel
    # # Action Cable Channel Streams
    #
    # Streams allow channels to route broadcastings to the subscriber. A
    # broadcasting is, as discussed elsewhere, a pubsub queue where any data placed
    # into it is automatically sent to the clients that are connected at that time.
    # It's purely an online queue, though. If you're not streaming a broadcasting at
    # the very moment it sends out an update, you will not get that update, even if
    # you connect after it has been sent.
    #
    # Most commonly, the streamed broadcast is sent straight to the subscriber on
    # the client-side. The channel just acts as a connector between the two parties
    # (the broadcaster and the channel subscriber). Here's an example of a channel
    # that allows subscribers to get all new comments on a given page:
    #
    # ```
    # class CommentsChannel < ApplicationCable::Channel
    #   def follow(data)
    #     stop_all_streams
    #     stream_from "comments_for_#{data['recording_id']}"
    #   end
    #
    #   def unfollow
    #     stop_all_streams
    #   end
    # end
    # ```
    #
    # Based on the above example, the subscribers of this channel will get whatever
    # data is put into the, let's say, `comments_for_45` broadcasting as soon as
    # it's put there.
    #
    # An example broadcasting for this channel looks like so:
    #
    # ```
    # ActionCable.server.broadcast "comments_for_45", { author: 'DHH', content: 'Rails is just swell' }
    # ```
    #
    # If you have a stream that is related to a model, then the broadcasting used
    # can be generated from the model and channel. The following example would
    # subscribe to a broadcasting like `comments:Z2lkOi8vVGVzdEFwcC9Qb3N0LzE`.
    #
    # ```
    # class CommentsChannel < ApplicationCable::Channel
    #   def subscribed
    #     post = Post.find(params[:id])
    #     stream_for post
    #   end
    # end
    # ```
    #
    # You can then broadcast to this channel using:
    #
    # ```
    # CommentsChannel.broadcast_to(@post, @comment)
    # ```
    #
    # If you don't just want to parlay the broadcast unfiltered to the subscriber,
    # you can also supply a callback that lets you alter what is sent out. The below
    # example shows how you can use this to provide performance introspection in the
    # process:
    #
    # ```
    # class ChatChannel < ApplicationCable::Channel
    #   def subscribed
    #     @room = Chat::Room[params[:room_number]]
    #
    #     stream_for @room, coder: ActiveSupport::JSON do |message|
    #       if message['originated_at'].present?
    #         elapsed_time = (Time.now.to_f - message['originated_at']).round(2)
    #
    #         ActiveSupport::Notifications.instrument :performance, measurement: 'Chat.message_delay', value: elapsed_time, action: :timing
    #         logger.info "Message took #{elapsed_time}s to arrive"
    #       end
    #
    #       transmit message
    #     end
    #   end
    # end
    # ```
    #
    # You can stop streaming from all broadcasts by calling #stop_all_streams.
    module Streams
      extend ActiveSupport::Concern

      # Start streaming from the named `broadcasting` pubsub queue. Optionally, you
      # can pass a `callback` that'll be used instead of the default of just
      # transmitting the updates straight to the subscriber. Pass `coder:
      # ActiveSupport::JSON` to decode messages as JSON before passing to the
      # callback. Defaults to `coder: nil` which does no decoding, passes raw
      # messages.
      #
      # Streaming from a `broadcasting` this channel instance already streams from
      # is deprecated and will raise an error in Rails 8.3. Call #stop_stream_from
      # first to replace the stream, or handle its messages in a single callback.
      def stream_from(broadcasting, callback = nil, coder: nil, &block)
        return if unsubscribed?

        broadcasting = String(broadcasting)

        # Warn before deferring the confirmation. When deprecations raise, nothing
        # would send a confirmation deferred here.
        if streams.key?(broadcasting)
          ActionCable.deprecator.warn(
            "#{self.class.name} is already streaming from #{broadcasting.inspect}. " \
            "Streaming more than once from the same broadcasting in a channel instance " \
            "is deprecated and will raise an error in Rails 8.3. Call `stop_stream_from` " \
            "or `stop_stream_for` first, or handle the messages in a single callback."
          )
        end

        # Don't send the confirmation until pubsub#subscribe is successful
        defer_subscription_confirmation!

        # Build a stream handler by wrapping the user-provided callback with a decoder
        # or defaulting to a JSON-decoding retransmitter.
        handler = build_stream_handler(broadcasting, callback || block, coder: coder)
        (streams[broadcasting] ||= []) << handler

        pubsub.subscribe(broadcasting, handler, lambda do
          ensure_confirmation_sent
          logger.info "#{self.class.name} is streaming from #{broadcasting}"
        end)
      end

      # Start streaming the pubsub queue for the `broadcastables` in this channel. Optionally,
      # you can pass a `callback` that'll be used instead of the default of just
      # transmitting the updates straight to the subscriber.
      #
      # Pass `coder: ActiveSupport::JSON` to decode messages as JSON before passing to
      # the callback. Defaults to `coder: nil` which does no decoding, passes raw
      # messages.
      def stream_for(broadcastables, ...)
        stream_from(broadcasting_for(broadcastables), ...)
      end

      # Unsubscribes streams from the named `broadcasting`.
      #
      #: (String | Symbol) -> void
      def stop_stream_from(broadcasting)
        broadcasting = String(broadcasting)

        callbacks = streams.delete(broadcasting)
        if callbacks
          callbacks.each { |callback| pubsub.unsubscribe(broadcasting, callback) }
          logger.info "#{self.class.name} stopped streaming from #{broadcasting}"
        end
      end

      # Unsubscribes streams for the `model`.
      #
      #: (top) -> void
      def stop_stream_for(model)
        stop_stream_from(broadcasting_for(model))
      end

      # Unsubscribes all streams associated with this channel from the pubsub queue.
      #
      #: () -> void
      def stop_all_streams
        streams.each do |broadcasting, callbacks|
          callbacks.each { |callback| pubsub.unsubscribe broadcasting, callback }
          logger.info "#{self.class.name} stopped streaming from #{broadcasting}"
        end.clear
      end

      # Calls stream_for with the given `model` if it's present to start streaming,
      # otherwise rejects the subscription.
      #
      #: (top) -> void
      def stream_or_reject_for(model)
        if model
          stream_for model
        else
          reject
        end
      end

      private
        delegate :pubsub, to: :connection

        def streams
          @_streams ||= {}
        end

        def build_stream_handler(broadcasting, user_handler, coder: nil)
          handler = stream_handler(broadcasting, user_handler, coder: coder)

          if user_handler
            # Run user callbacks on the worker pool rather than blocking the adapter.
            -> message do
              connection.perform_work handler, :call, message
            end
          else
            # Default handlers run where the adapter calls them. Log errors that
            # make it past any application-provided handler decoration.
            wrapped = -> message do
              handler.call(message)
            rescue StandardError => error
              logger.error "There was an exception - #{error.class}(#{error.message})"
              logger.error error.backtrace.join("\n")
            end

            if handler.is_a?(SubscriptionAdapter::SubscriberMap::BroadcastSubscriber)
              # Keep sharing the encoded broadcast across subscribers.
              SubscriptionAdapter::SubscriberMap::BroadcastSubscriber.new(&wrapped)
            else
              wrapped
            end
          end
        end

        # May be overridden to add instrumentation, logging, specialized error handling,
        # or other forms of handler decoration.
        #
        def stream_handler(broadcasting, user_handler, coder: nil)
          if user_handler
            stream_decoder user_handler, coder: coder
          else
            default_stream_handler broadcasting, coder: coder
          end
        end

        # May be overridden to change the default stream handling behavior which decodes
        # JSON and transmits to the client.
        def default_stream_handler(broadcasting, coder:)
          # Channels that override transmit get every broadcast through it, decoded
          # for each subscriber.
          if !coder && method(:transmit).owner == ActionCable::Channel::Base
            return broadcast_stream_handler(broadcasting)
          end

          coder ||= ActiveSupport::JSON
          stream_transmitter stream_decoder(coder: coder), broadcasting: broadcasting
        end

        # Transmits like the default stream handler, with the same debug log and
        # `transmit.action_cable` event, but decodes a broadcast once and encodes it
        # once per channel identifier rather than once per subscriber.
        def broadcast_stream_handler(broadcasting)
          via = "streamed from #{broadcasting}"

          SubscriptionAdapter::SubscriberMap::BroadcastSubscriber.new do |message|
            instrument_transmit(message.decoded, via) do
              connection.raw_transmit message.encoded_for(@identifier)
            end
          end
        end

        def stream_decoder(handler = nil, coder:)
          if coder
            -> message do
              message = coder.decode(message)

              if handler
                handler.(message)
              else
                message
              end
            end
          else
            handler
          end
        end

        def stream_transmitter(handler = nil, broadcasting:)
          via = "streamed from #{broadcasting}"

          -> (message) do
            message = handler.(message) if handler
            transmit message, via: via
          end
        end
    end
  end
end
