# frozen_string_literal: true

require "helper"
require "jobs/hello_job"
require "jobs/enqueue_error_job"
require "jobs/multiple_kwargs_job"
require "active_support/core_ext/integer/time"
require "active_support/core_ext/numeric/time"
require "minitest/mock"

class QueuingTest < ActiveSupport::TestCase
  setup do
    JobBuffer.clear
  end

  test "run queued job" do
    HelloJob.perform_later
    assert_equal "David says hello", JobBuffer.last_value
  end

  test "run queued job with arguments" do
    HelloJob.perform_later "Jamie"
    assert_equal "Jamie says hello", JobBuffer.last_value
  end

  test "run queued job later" do
    result = HelloJob.set(wait_until: 1.second.ago).perform_later "Jamie"
    assert result
  rescue NotImplementedError
    pass
  end

  test "job returned by enqueue has the arguments available" do
    job = HelloJob.perform_later "Jamie"
    assert_equal [ "Jamie" ], job.arguments
  end

  test "job returned by perform_at has the timestamp available" do
    job = HelloJob.set(wait_until: Time.utc(2014, 1, 1)).perform_later
    assert_equal Time.utc(2014, 1, 1), job.scheduled_at
  rescue NotImplementedError
    pass
  end

  test "set with a calendar duration wait schedules the job by the calendar" do
    travel_to Time.utc(2026, 1, 15, 12) do
      assert_equal Time.utc(2026, 2, 15, 12), HelloJob.new.set(wait: 1.month).scheduled_at
      assert_equal Time.utc(2027, 1, 15, 12), HelloJob.new.set(wait: 1.year).scheduled_at
    end
  end

  test "set with a day wait schedules the job by the calendar across a DST change" do
    Time.use_zone("America/New_York") do
      travel_to Time.zone.local(2026, 3, 7, 12) do
        assert_equal Time.zone.local(2026, 3, 8, 12), HelloJob.new.set(wait: 1.day).scheduled_at
      end
    end
  end

  test "set with a numeric wait schedules the job that many seconds later" do
    travel_to Time.utc(2026, 1, 15, 12) do
      assert_equal Time.utc(2026, 1, 15, 12, 0, 10), HelloJob.new.set(wait: 10).scheduled_at
      assert_equal Time.utc(2026, 1, 15, 12, 0, 2.5), HelloJob.new.set(wait: 2.5).scheduled_at
      assert_equal Time.utc(2026, 1, 15, 12, 5), HelloJob.new.set(wait: 5.minutes).scheduled_at
    end
  end

  test "job is yielded to block after enqueue with successfully_enqueued property set" do
    HelloJob.perform_later "John" do |job|
      assert_equal "John says hello", JobBuffer.last_value
      assert_equal [ "John" ], job.arguments
      assert_true job.successfully_enqueued?
      assert_nil job.enqueue_error
    end
  end

  test "configured job is yielded to block after enqueue with successfully_enqueued property set" do
    HelloJob.set(queue: :some_queue).perform_later "John" do |job|
      assert_equal "John says hello", JobBuffer.last_value
      assert_equal [ "John" ], job.arguments
      assert_equal "some_queue", job.queue_name
      assert_true job.successfully_enqueued?
    end
  end

  test "when enqueuing raises an EnqueueError job is yielded to block with error set on job" do
    EnqueueErrorJob.perform_later do |job|
      assert_false job.successfully_enqueued?
      assert_equal ActiveJob::EnqueueError, job.enqueue_error.class
    end
  end

  test "enqueue_error is cleared when the same job is successfully re-enqueued" do
    EnqueueErrorJob::EnqueueErrorAdapter.should_raise_sequence = [ true, false ]
    job = EnqueueErrorJob.new

    assert_false job.enqueue
    assert_equal ActiveJob::EnqueueError, job.enqueue_error.class

    assert_equal job, job.enqueue
    assert job.successfully_enqueued?
    assert_nil job.enqueue_error
  ensure
    EnqueueErrorJob::EnqueueErrorAdapter.should_raise_sequence = []
  end

  test "run multiple queued jobs" do
    ActiveJob.perform_all_later(HelloJob.new("Jamie"), HelloJob.new("John"))
    assert_equal ["Jamie says hello", "John says hello"], JobBuffer.values.sort
  end

  test "run multiple queued jobs passed as array" do
    ActiveJob.perform_all_later([HelloJob.new("Jamie"), HelloJob.new("John")])
    assert_equal ["Jamie says hello", "John says hello"], JobBuffer.values.sort
  end

  test "run multiple queued jobs of different classes" do
    ActiveJob.perform_all_later([HelloJob.new("Jamie"), MultipleKwargsJob.new(argument1: "John", argument2: 42)])
    assert_equal ["Jamie says hello", "Job with argument1: John, argument2: 42"], JobBuffer.values.sort
  end

  test "perform_all_later enqueues jobs with schedules" do
    scheduled_job_1 = HelloJob.new("Scheduled 2014")
    scheduled_job_1.set(wait_until: Time.utc(2014, 1, 1))

    scheduled_job_2 = HelloJob.new("Scheduled 2015")
    scheduled_job_2.scheduled_at = Time.utc(2015, 1, 1)

    ActiveJob.perform_all_later(scheduled_job_1, scheduled_job_2)
    assert_equal ["Scheduled 2014 says hello", "Scheduled 2015 says hello"], JobBuffer.values.sort
  rescue NotImplementedError
    pass
  end

  test "perform_all_later instrumentation" do
    jobs = HelloJob.new("Jamie"), HelloJob.new("John")

    notification = assert_notification("enqueue_all.active_job", jobs:, enqueued_count: 2) do
      ActiveJob.perform_all_later(jobs)
    end

    assert notification.payload[:adapter]
  end

  test "perform_all_later clears a stale enqueue_error when the job is successfully enqueued" do
    EnqueueErrorJob::EnqueueErrorAdapter.should_raise_sequence = [ true, false ]
    job = EnqueueErrorJob.new

    assert_false job.enqueue
    assert_equal ActiveJob::EnqueueError, job.enqueue_error.class

    ActiveJob.perform_all_later(job)

    assert job.successfully_enqueued?
    assert_nil job.enqueue_error
  ensure
    EnqueueErrorJob::EnqueueErrorAdapter.should_raise_sequence = []
  end
end
