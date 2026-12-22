# frozen_string_literal: true

require "abstract_unit"
require "active_job"
require "mailers/base_mailer"
require "mailers/delayed_mailer"
require "mailers/params_mailer"

class MessageDeliveryTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper

  setup do
    @previous_logger = ActiveJob::Base.logger
    @previous_delivery_method = ActionMailer::Base.delivery_method

    ActiveJob::Base.logger = Logger.new(nil)
    ActionMailer::Base.delivery_method = :test

    ActiveJob::Base.queue_adapter.perform_enqueued_at_jobs = true
    ActiveJob::Base.queue_adapter.perform_enqueued_jobs = true

    DelayedMailer.last_error = nil
    DelayedMailer.last_rescue_from_instance = nil

    @mail = DelayedMailer.test_message(1, 2, 3)
  end

  teardown do
    ActionMailer::Base.deliveries.clear

    ActiveJob::Base.logger = @previous_logger
    ActionMailer::Base.delivery_method = @previous_delivery_method

    DelayedMailer.last_error = nil
    DelayedMailer.last_rescue_from_instance = nil
  end

  test "should have a message" do
    assert @mail.message
  end

  test "its message should be a Mail::Message" do
    assert_equal Mail::Message, @mail.message.class
  end

  test "should respond to .deliver_later" do
    assert_respond_to @mail, :deliver_later
  end

  test "should respond to .deliver_later!" do
    assert_respond_to @mail, :deliver_later!
  end

  test "should respond to .deliver_now" do
    assert_respond_to @mail, :deliver_now
  end

  test "should respond to .deliver_now!" do
    assert_respond_to @mail, :deliver_now!
  end

  test "should enqueue the email with :deliver_now delivery method" do
    assert_performed_with(job: ActionMailer::MailDeliveryJob, args: ["DelayedMailer", "test_message", "deliver_now", args: [1, 2, 3]]) do
      @mail.deliver_later
    end
  end

  test "should enqueue the email with :deliver_now! delivery method" do
    assert_performed_with(job: ActionMailer::MailDeliveryJob, args: ["DelayedMailer", "test_message", "deliver_now!", args: [1, 2, 3]]) do
      @mail.deliver_later!
    end
  end

  test "should enqueue delivery with a delay" do
    travel_to Time.new(2004, 11, 24, 1, 4, 44) do
      assert_performed_with(job: ActionMailer::MailDeliveryJob, at: Time.current + 10.minutes, args: ["DelayedMailer", "test_message", "deliver_now", args: [1, 2, 3]]) do
        @mail.deliver_later wait: 10.minutes
      end
    end
  end

  test "should enqueue delivery with a priority" do
    job = @mail.deliver_later priority: 10
    assert_equal 10, job.priority
  end

  test "should enqueue delivery at a specific time" do
    later_time = Time.current + 1.hour
    assert_performed_with(job: ActionMailer::MailDeliveryJob, at: later_time, args: ["DelayedMailer", "test_message", "deliver_now", args: [1, 2, 3]]) do
      @mail.deliver_later wait_until: later_time
    end
  end

  test "should enqueue delivery on the correct queue" do
    assert_performed_with(job: ActionMailer::MailDeliveryJob, args: ["DelayedMailer", "test_message", "deliver_now", args: [1, 2, 3]], queue: "delayed_mailers") do
      @mail.deliver_later
    end
  end

  test "should enqueue delivery with the correct job" do
    old_delivery_job = DelayedMailer.delivery_job
    DelayedMailer.delivery_job = DummyJob

    assert_performed_with(job: DummyJob, args: ["DelayedMailer", "test_message", "deliver_now", args: [1, 2, 3]]) do
      @mail.deliver_later
    end

    DelayedMailer.delivery_job = old_delivery_job
  end

  class DummyJob < ActionMailer::MailDeliveryJob; end

  test "delivery queue can be overridden when enqueuing mail" do
    assert_performed_with(job: ActionMailer::MailDeliveryJob, args: ["DelayedMailer", "test_message", "deliver_now", args: [1, 2, 3]], queue: "another_queue") do
      @mail.deliver_later(queue: :another_queue)
    end
  end

  test "delivery queue can be overridden in subclasses" do
    previous_queue_name = DelayedMailer.deliver_later_queue_name
    DelayedMailer.deliver_later_queue_name = :throttled_mailers

    assert_equal :throttled_mailers, DelayedMailer.deliver_later_queue_name
    assert_equal :mailers, ActionMailer::Base.deliver_later_queue_name

    assert_performed_with(job: ActionMailer::MailDeliveryJob, args: ["DelayedMailer", "test_message", "deliver_now", args: []], queue: "throttled_mailers") do
      DelayedMailer.test_message.deliver_later
    end
  ensure
    DelayedMailer.deliver_later_queue_name = previous_queue_name
  end

  test "deliver_later after accessing the message is disallowed" do
    @mail.message # Load the message, which calls the mailer method.

    assert_raise RuntimeError do
      @mail.deliver_later
    end
  end

  test "deliver_all_later after accessing a message is disallowed" do
    mail1 = DelayedMailer.test_message(1)
    mail2 = DelayedMailer.test_message(2)
    mail2.message # Load the message, which calls the mailer method.

    assert_no_enqueued_jobs do
      assert_raise(RuntimeError, match: "accessed the message before asking") do
        ActionMailer.deliver_all_later(mail1, mail2)
      end
    end
  end

  test "deliver_all_later! after accessing a message is disallowed" do
    mail1 = DelayedMailer.test_message(1)
    mail2 = DelayedMailer.test_message(2)
    mail2.message # Load the message, which calls the mailer method.

    assert_no_enqueued_jobs do
      assert_raise(RuntimeError, match: "accessed the message before asking") do
        ActionMailer.deliver_all_later!(mail1, mail2)
      end
    end
  end

  test "deliver_all_later enqueues multiple deliveries" do
    mail1 = DelayedMailer.test_message(1)
    mail2 = DelayedMailer.test_kwargs(argument: 1)

    assert_performed_with(job: ActionMailer::MailDeliveryJob, args: ["DelayedMailer", "test_message", "deliver_now", params: nil, args: [1]]) do
      assert_performed_with(job: ActionMailer::MailDeliveryJob, args: ["DelayedMailer", "test_kwargs", "deliver_now", params: nil, args: [], kwargs: { argument: 1 }]) do
        ActionMailer.deliver_all_later(mail1, mail2)
      end
    end
  end

  test "deliver_all_later! enqueues multiple deliveries" do
    mail1 = DelayedMailer.test_message(1)
    mail2 = DelayedMailer.test_kwargs(argument: 1)

    assert_performed_with(job: ActionMailer::MailDeliveryJob, args: ["DelayedMailer", "test_message", "deliver_now!", params: nil, args: [1]]) do
      assert_performed_with(job: ActionMailer::MailDeliveryJob, args: ["DelayedMailer", "test_kwargs", "deliver_now!", params: nil, args: [], kwargs: { argument: 1 }]) do
        ActionMailer.deliver_all_later!(mail1, mail2)
      end
    end
  end

  test "deliver_all_later does not inline process the mailers" do
    mail1 = DelayedMailer.test_message(1)
    mail2 = DelayedMailer.test_message(2)

    ActionMailer.deliver_all_later(mail1, mail2)

    assert_not mail1.processed?
    assert_not mail2.processed?

    mail1 = DelayedMailer.test_message(1)
    mail2 = DelayedMailer.test_message(2)

    ActionMailer.deliver_all_later([mail1, mail2])

    assert_not mail1.processed?
    assert_not mail2.processed?
  end

  test "deliver_all_later enqueues multiple deliveries with correct jobs" do
    old_delivery_job = BaseMailer.delivery_job
    BaseMailer.delivery_job = DummyJob

    mail1 = DelayedMailer.test_message
    mail2 = BaseMailer.welcome

    assert_performed_with(job: ActionMailer::MailDeliveryJob, args: ["DelayedMailer", "test_message", "deliver_now", params: nil, args: []]) do
      assert_performed_with(job: DummyJob, args: ["BaseMailer", "welcome", "deliver_now", params: nil, args: []]) do
        ActionMailer.deliver_all_later(mail1, mail2)
      end
    end
  ensure
    BaseMailer.delivery_job = old_delivery_job
  end

  test "deliver_all_later enqueues multiple deliveries with custom options" do
    mail1 = DelayedMailer.test_message(1)
    mail2 = DelayedMailer.test_message(2)

    assert_performed_with(job: ActionMailer::MailDeliveryJob, args: ["DelayedMailer", "test_message", "deliver_now", params: nil, args: [1]], queue: "another_queue") do
      assert_performed_with(job: ActionMailer::MailDeliveryJob, args: ["DelayedMailer", "test_message", "deliver_now", params: nil, args: [2]], queue: "another_queue") do
        ActionMailer.deliver_all_later(mail1, mail2, queue: :another_queue)
      end
    end
  end

  test "deliver_all_later enqueues parameterized emails" do
    mail1 = DelayedMailer.test_message(1)
    mail2 = ParamsMailer.with(inviter: "david@basecamp.com", invitee: "jason@basecamp.com").invitation

    assert_performed_with(job: ActionMailer::MailDeliveryJob, args: ["DelayedMailer", "test_message", "deliver_now", params: nil, args: [1]]) do
      assert_performed_with(job: ActionMailer::MailDeliveryJob,
                            args: ["ParamsMailer", "invitation", "deliver_now", args: [], params: { inviter: "david@basecamp.com", invitee: "jason@basecamp.com" }]) do
        ActionMailer.deliver_all_later(mail1, mail2)
      end
    end
  end

  test "job delegates error handling to mailer" do
    # Superclass not rescued by mailer's rescue_from RuntimeError
    message = DelayedMailer.test_raise("StandardError")
    assert_raise(StandardError) { message.deliver_later }
    assert_nil DelayedMailer.last_error
    assert_nil DelayedMailer.last_rescue_from_instance

    # Rescued by mailer's rescue_from RuntimeError
    message = DelayedMailer.test_raise("DelayedMailerError")
    assert_nothing_raised { message.deliver_later }
    assert_equal "boom", DelayedMailer.last_error.message
    assert_kind_of DelayedMailer, DelayedMailer.last_rescue_from_instance
  end

  class DeserializationErrorFixture
    include GlobalID::Identification

    def self.find(id)
      raise "boom, missing find"
    end

    # GlobalID::Locator.fetch, used during argument deserialization, looks
    # records up through a non-raising finder, so blow up here too.
    def self.where(id:)
      raise "boom, missing find"
    end

    attr_reader :id
    def initialize(id = 1)
      @id = id
    end

    def to_global_id(options = {})
      super app: "foo"
    end
  end

  test "job delegates deserialization errors to mailer class" do
    # Inject an argument that can't be deserialized.
    message = DelayedMailer.test_message(DeserializationErrorFixture.new)

    # DeserializationError is raised, rescued, and delegated to the handler
    # on the mailer class.
    assert_nothing_raised { message.deliver_later }
    assert_equal DelayedMailer, DelayedMailer.last_rescue_from_instance
    assert_match "Error while trying to deserialize arguments:", DelayedMailer.last_error.message
    assert_match "boom, missing find", DelayedMailer.last_error.message
  end

  test "allows for keyword arguments" do
    assert_performed_with(job: ActionMailer::MailDeliveryJob, args: ["DelayedMailer", "test_kwargs", "deliver_now", args: [], kwargs: { argument: 1 }]) do
      message = DelayedMailer.test_kwargs(argument: 1)
      message.deliver_later
    end
  end

  test "performs a delivery job enqueued by an older release with the keyword arguments inside args" do
    job_data = ActionMailer::MailDeliveryJob.new("DelayedMailer", "test_kwargs", "deliver_now", args: [{ argument: 1 }]).serialize
    legacy_keywords = job_data["arguments"].last["args"].last
    legacy_keywords["_aj_ruby2_keywords"] = legacy_keywords.delete("_aj_symbol_keys")

    assert_difference -> { ActionMailer::Base.deliveries.size } do
      ActiveJob::Base.execute(job_data)
    end
    assert_nil DelayedMailer.last_error
  end
end
