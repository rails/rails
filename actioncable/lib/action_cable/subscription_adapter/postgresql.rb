# frozen_string_literal: true

gem "pg", "~> 1.1"
require "pg"
require "openssl"

module ActionCable
  module SubscriptionAdapter
    class PostgreSQL < Base # :nodoc:
      prepend ChannelPrefix

      def initialize(*)
        super
        @mutex = Mutex.new
        @listener = nil
      end

      def broadcast(channel, payload)
        with_broadcast_connection do |pg_conn|
          pg_conn.exec("NOTIFY #{pg_conn.escape_identifier(channel_identifier(channel))}, '#{pg_conn.escape_string(payload)}'")
        end
      end

      def subscribe(channel, callback, success_callback = nil)
        listener.add_subscriber(channel_identifier(channel), callback, success_callback)
      end

      def unsubscribe(channel, callback)
        listener.remove_subscriber(channel_identifier(channel), callback)
      end

      def shutdown
        # A listener that was shut down stays that way, also one that never
        # had a thread: it starts none for a subscribe that comes later.
        listener.shutdown
      end

      def with_subscriptions_connection(&block) # :nodoc:
        # Action Cable is taking ownership over this database connection, and will
        # perform the necessary cleanup tasks.
        # We purposely avoid #checkout to not end up with a pinned connection
        ar_conn = ActiveRecord::Base.connection_pool.new_connection
        pg_conn = ar_conn.raw_connection

        verify!(pg_conn)
        pg_conn.exec("SET application_name = #{pg_conn.escape_identifier(identifier)}")
        yield pg_conn
      ensure
        ar_conn&.disconnect!
      end

      def with_broadcast_connection(&block) # :nodoc:
        ActiveRecord::Base.connection_pool.with_connection do |ar_conn|
          pg_conn = ar_conn.raw_connection
          verify!(pg_conn)
          yield pg_conn
        end
      end

      private
        def channel_identifier(channel)
          # PostgreSQL identifiers are limited to NAMEDATALEN-1 (63) **bytes**, not
          # characters, and are silently truncated past that. Truncation makes the
          # name we LISTEN/subscribe under differ from the one wait_for_notify hands
          # back, so notifications would miss their subscribers. Hash on byte length
          # so multibyte channel names that exceed the limit stay within it.
          # See https://www.postgresql.org/docs/current/sql-syntax-lexical.html#SQL-SYNTAX-IDENTIFIERS
          channel.bytesize > 63 ? OpenSSL::Digest::SHA1.hexdigest(channel) : channel
        end

        def listener
          @listener || @mutex.synchronize { @listener ||= Listener.new(self, executor) }
        end

        def verify!(pg_conn)
          unless pg_conn.is_a?(PG::Connection)
            raise "The Active Record database must be PostgreSQL in order to use the PostgreSQL Action Cable storage adapter"
          end
        end

        class Listener < SubscriberMap::Async
          def initialize(adapter, executor)
            super(executor)

            @adapter = adapter
            @queue = Queue.new
            @lock = Mutex.new
            @thread = nil
            @stopping = false
          end

          def listen
            @adapter.with_subscriptions_connection do |pg_conn|
              catch :shutdown do
                loop do
                  until @queue.empty?
                    action, channel, callback = @queue.pop(true)

                    case action
                    when :listen
                      pg_conn.exec("LISTEN #{pg_conn.escape_identifier channel}")
                      @executor.post(&callback) if callback
                    when :unlisten
                      pg_conn.exec("UNLISTEN #{pg_conn.escape_identifier channel}")
                    when :shutdown
                      throw :shutdown
                    end
                  end

                  pg_conn.wait_for_notify(1) do |chan, pid, message|
                    broadcast(chan, message)
                  end
                end
              end
            end
          end

          def shutdown
            thread = @lock.synchronize do
              @stopping = true
              @thread
            end
            return unless thread

            @queue.push([:shutdown])
            Thread.pass while thread.alive?
          end

          def add_subscriber(channel, subscriber, on_success)
            # Once shut down, nothing listens, so a subscriber added to a channel
            # that still has one is not confirmed either.
            super(channel, subscriber, on_success && -> { on_success.call unless @stopping })
          end

          def add_channel(channel, on_success)
            @lock.synchronize do
              # Once shut down, the listener isn't started again.
              return if @stopping

              @thread ||= Thread.new do
                Thread.current.abort_on_exception = true
                listen
              end
              @queue.push([:listen, channel, on_success])
            end
          end

          def remove_channel(channel)
            @lock.synchronize do
              return if @stopping

              @queue.push([:unlisten, channel])
            end
          end
        end
    end
  end
end
