# frozen_string_literal: true

require "helper"
require "jobs/hello_job"
require "jobs/retry_job"
require "jobs/after_discard_retry_job"

class InstrumentationTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper

  setup do
    JobBuffer.clear
  end

  test "perform_now emits perform events" do
    events = capture_notifications(/perform.*\.active_job/) { HelloJob.perform_now("World!") }

    assert_equal 2, events.size
    assert_equal "perform_start.active_job", events[0].name
    assert_equal "perform.active_job", events[1].name
  end

  test "perform_later emits an enqueue event" do
    assert_notifications_count("enqueue.active_job", 1) { HelloJob.perform_later("World!") }
  end

  unless adapter_is?(:inline, :sneakers)
    test "retry emits an enqueue retry event" do
      assert_notifications_count("enqueue_retry.active_job", 1) { RetryJob.perform_later("DefaultsError", 2) }
    end

    test "retry exhaustion emits a retry_stopped event" do
      assert_notifications_count("retry_stopped.active_job", 1) { RetryJob.perform_later("CustomCatchError", 6) }
    end
  end

  test "discard emits a discard event" do
    assert_notifications_count("discard.active_job", 1) { RetryJob.perform_later("DiscardableError", 6) }
  end

  test "job is removed from the execution context after perform_now" do
    HelloJob.perform_now("World!")
    assert_nil ActiveSupport::ExecutionContext.to_h[:job]
  end

  test "job is in the execution context when discard_on reports an error" do
    job = AfterDiscardRetryJob.new("AfterDiscardRetryJob::ReportedError", 2)

    report = assert_error_reported(AfterDiscardRetryJob::ReportedError) { job.perform_now }

    assert_equal job.job_id, report.context[:job]&.job_id
    assert_nil ActiveSupport::ExecutionContext.to_h[:job]
  end

  test "unhandled job errors are reported once when wrapped in an executor" do
    job = AfterDiscardRetryJob.new("AfterDiscardRetryJob::UnhandledError", 2)

    reports = capture_error_reports do
      assert_raises(AfterDiscardRetryJob::UnhandledError) { ActiveSupport::Executor.wrap { job.perform_now } }
    end

    assert_equal 1, reports.size
    report = reports.first
    assert_not_predicate report, :handled?
    assert_equal job.job_id, report.context[:job]&.job_id
    assert_nil ActiveSupport::ExecutionContext.to_h[:job]
  end

  test "an escaping job error can be marshalled without dumping arbitrary job state" do
    job = AfterDiscardRetryJob.new("AfterDiscardRetryJob::UnhandledError", 2)
    job.instance_variable_set(:@callback, -> { })
    assert_raises(TypeError) { Marshal.dump(job) }

    error = assert_raises(AfterDiscardRetryJob::UnhandledError) { job.perform_now }
    loaded = Marshal.load(Marshal.dump(error))

    report = assert_error_reported(AfterDiscardRetryJob::UnhandledError) do
      ActiveSupport.error_reporter.report(loaded)
    end

    assert_equal job.job_id, report.context[:job]&.job_id
    assert_equal job.executions, report.context[:job].executions
    assert_equal job.serialize["arguments"], report.context[:job].serialize["arguments"]
  end

  class UnserializableArgumentJob < ActiveJob::Base
    def perform(_object)
      raise ArgumentError
    end
  end

  test "an escaping error from an anonymous job survives marshalling" do
    job = Class.new(UnserializableArgumentJob).new("argument")
    error = assert_raises(ArgumentError) { job.perform_now }

    loaded = Marshal.load(Marshal.dump(error))
    report = assert_error_reported(ArgumentError) { ActiveSupport.error_reporter.report(loaded) }
    assert_nil report.context[:job]
  end

  test "an escaping error survives marshalling after its job class is removed" do
    dump = stub_const(Object, :TemporaryJob, Class.new(UnserializableArgumentJob), exists: false) do
      error = assert_raises(ArgumentError) { TemporaryJob.perform_now("argument") }
      Marshal.dump(error)
    end

    loaded = Marshal.load(dump)
    report = assert_error_reported(ArgumentError) { ActiveSupport.error_reporter.report(loaded) }
    assert_nil report.context[:job]
    assert_instance_of ArgumentError, Marshal.load(Marshal.dump(loaded))
  end

  test "an escaping job error can be marshalled when the job arguments can't be serialized" do
    job = UnserializableArgumentJob.new(Object.new)
    assert_raises(ActiveJob::SerializationError) { job.serialize }

    error = assert_raises(ArgumentError) { job.perform_now }
    loaded = Marshal.load(Marshal.dump(error))

    report = assert_error_reported(ArgumentError) do
      ActiveSupport.error_reporter.report(loaded)
    end

    assert_nil report.context[:job]
  end
end
