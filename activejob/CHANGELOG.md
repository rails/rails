*   Add `config.active_job.immutable_arguments` to keep job argument mutations
    from leaking into retries.

    When enabled, Active Job copies string, array, and hash arguments before
    calling `perform`. Mutations of those parameters no longer change the
    arguments used on the next retry. GlobalID records and other arguments are
    passed through unchanged. Mutating `job.arguments` still updates the stored
    arguments, so jobs that intentionally persist state there continue to work.

    New applications (`config.load_defaults 8.2`) enable this by default.
    Existing applications keep the previous behavior until they opt in via
    `config/initializers/new_framework_defaults_8_2.rb` or by setting
    `config.active_job.immutable_arguments = true`.

    *Said Kaldybaev*
*   Restore the order of symbol keys when deserializing a Hash job argument.

    Queue backends that keep job arguments in a PostgreSQL `jsonb` column, like
    GoodJob, don't preserve the order of the keys. Active Storage variants with
    more than one transformation were then generated under a digest that is never
    looked up. The order is now taken from the list of symbol keys serialized
    with the Hash, so jobs already in the queue are fixed too, unless an older
    version enqueued them from arguments that had already lost their order.
    Hashes with String keys are still deserialized in the order the queue returns.

    *Shoaib Malik*

*   Keep the current locale of jobs enqueued after the transaction commits.

    With `enqueue_after_transaction_commit`, a job enqueued in a transaction
    inside `I18n.with_locale` was serialized after the block had ended, so it
    ran in the locale current at commit time instead. This also affected
    emails sent with `deliver_later`.

    *Andy Wang*

*   Fix durations with a `BigDecimal` value passed as job arguments.

    A duration such as `BigDecimal("1.5").days` came back from JSON with a
    String value, so it no longer equaled the original and arithmetic on it
    raised. Sidekiq refused to enqueue such a job by default.

    *Andy Wang*

*   Add `config.active_job.execution_timeout` to set a cooperative deadline for each job.

    See `ActiveSupport.deadline`.

    *Jean Boussier*

*   Fix `assert_enqueued_with` and `assert_performed_with` matching a job
    scheduled a whole second away from the given `at:` time.

    Fixes #52478.

    *Steve Polito*

*   Ignore unrelated jobs with missing records in `assert_enqueued_with` and
    `assert_performed_with`.

    A job ruled out by its class or an explicit queue, priority, or scheduled
    time no longer raises a deserialization error when one of its arguments
    references a deleted record.

    *Andy Wang*

*   Schedule jobs by the calendar when `wait:` is a calendar duration.

    `MyJob.set(wait: 1.month).perform_later` converted the wait to the length
    of an average month in seconds, so the job was scheduled hours or days away
    from the same day next month. `1.year` waits drifted the same way, and
    `1.day` waits were off by an hour across a DST change. Durations are now
    applied like `1.month.from_now`.

    *Andy Wang*

*   Raise `NotImplementedError` when adding a custom serializer without a public `#klass` method.

    A serializer whose `#klass` method is private or missing was deprecated in
    Rails 8.1.

    *Rafael Mendonça França*

*   Locate an Array of records passed to a job with one query per model.

    `MyJob.perform_later(users)` used to run one query per record when the
    job was performed. If a record appears more than once in the Array, each
    position now gets the same instance.

    *Bruno Costanzo*

*   Remove the job from the execution context after `perform_now`.

    *Azmi Muwahid*

*   Fix `ActiveJob::Core#serialize` converting the given `scheduled_at` to UTC in place.

    `MyJob.set(wait_until: time).perform_later` used `Time#utc`, which changes
    the receiver. The caller's `time` was converted to UTC after enqueue.

    *Bruno Costanzo*

*   Don't modify the job data a job was deserialized from when it's retried.

    ```ruby
    job_data = RemoteServiceJob.new.serialize # retry_on Net::OpenTimeout
    ActiveJob::Base.execute(job_data)         # fails with Net::OpenTimeout, is retried
    job_data["exception_executions"]          # => {"[Net::OpenTimeout]" => 1}, now {}
    ```

    Retries no longer mutate `exception_executions` on the job returned by
    `perform_later`, or on the job data in `performed_jobs`.

    *Yaroslav Markin*

*   Fix continuation step cursors losing their type when a job is interrupted
    and resumed.

    Cursors are now serialized like job arguments, so a resumed step sees the
    same object it set before the interruption — for example a `Date`, `Time`,
    or an Active Record object — instead of a raw JSON string.

    *Kenta Ishizaki*

*   Add `ActiveJob::DeserializationError::RecordNotFound`, raised when argument
    deserialization fails because a referenced record could not be found, and not
    for any other reason.

    Its parent class, `ActiveJob::DeserializationError` is raised when any error
    happens during argument deserialization, including transient database errors,
    and discarding a job based only on this exception might lead to losing
    relevant, perfectly fine jobs.

    Instead, `ActiveJob::DeserializationError::RecordNotFound` is raised only when
    a record referenced by the arguments through a Global ID no longer exists, so
    jobs can discard on missing records specifically:

    ```ruby
    discard_on ActiveJob::DeserializationError::RecordNotFound
    ```

    Existing handlers for the parent class continue to work as before.

    Note that a record that is missing when arguments are deserialized is no
    longer reported as `ActiveRecord::RecordNotFound`, so jobs that relied on
    `discard_on ActiveRecord::RecordNotFound` to discard it should discard
    `ActiveJob::DeserializationError::RecordNotFound` instead. `ActiveRecord::RecordNotFound`
    still applies to records that go missing while the job runs.

    *Rosa Gutiérrez*

*   Allow `retry_on` to accept a Float for `:wait`.

    Similar to `ActiveJob.set(wait: 1.5)`, allow a Float to be passed.
    Also, passing an unsupported `:wait` type will now raise when loading the
    job class.

    *Kenta Ishizaki, Petrik de Heus*

*   Allow queue adapters to inspect a job when deciding whether to interrupt at
    a checkpoint, and to optionally return a specific interruption reason.

    Queue adapters that implement `stopping?` must accept the job as an
    optional positional argument, i.e. `def stopping?(job = nil)`, in order to
    work with this version and older versions of Rails. A `true` return value
    will use 'stopping' as the interruption reason, any other truthy value will
    be used as-is.

    *Bart de Water*

*   Add `ActiveJob::Attributes` for declaring typed attributes that persist across
    job serialization and deserialization. It is included by `ActiveJob::Continuable`
    but can also be used standalone.

    It uses the Active Model Attributes API to define typed, defaulted
    attributes on jobs. Attribute values are automatically included in the
    serialized job data and restored on deserialization, eliminating the need
    to manually override `serialize` and `deserialize`.

    This is especially useful with `ActiveJob::Continuable`, where a job may be
    interrupted and resumed and attributes are preserved across resumptions.

    ```ruby
    class SubmitEnrollmentJob < ApplicationJob
      include ActiveJob::Continuable

      attribute :payment_token, :string
      attribute :billing_profile_id, :integer

      def perform(enrollment)
        step(:tokenize_payment_instrument) do
          self.payment_token = PaymentGateway.tokenize(enrollment.user.payment_instrument)
        end

        step(:create_billing_profile) do
          self.billing_profile_id = BillingProfileApi.create(customer_id: enrollment.user_id)
        end

        step(:submit_enrollment) do
          submission_id = EnrollmentApi.submit(enrollment, billing_profile_id)
          enrollment.update!(status: 'processing', submission_id: submission_id)
        end
      end
    end
    ```

    *Bart de Water*

*   Deprecate built-in `queue_classic` Active Job adapter.

    *Harun Sabljaković, Wojciech Wnętrzak*

*   Allow `retry_on` `wait` procs to accept the error as a second argument.

    Procs with arity 1 continue to receive only the execution count.

    ```ruby
    class RemoteServiceJob < ActiveJob::Base
      retry_on CustomError, wait: ->(executions, error) { error.retry_after || executions * 2 }

      def perform
        # ...
      end
    end
    ```

    *JP Camara*

*   Deprecate built-in `resque` adapter.

    If you're using this adapter, upgrade to `resque` 3.0 or later to use the `resque` gem's adapter.

    *zzak, Wojciech Wnętrzak*

*   Remove deprecated `sidekiq` Active Job adapter.

    The adapter is available in the `sidekiq` gem.

    *Wojciech Wnętrzak*

*   Deprecate built-in `delayed_job` adapter.

    If you're using this adapter, upgrade to `delayed_job` 4.2.0 or later to use the `delayed_job` gem's adapter.

    *Dino Maric, David Genord II, Wojciech Wnętrzak*

*   Deprecate built-in `backburner` adapter.

    *Dino Maric, Nathan Esquenazi, Earlopain*

*   Jobs are now enqueued after transaction commit.

    This fixes that jobs would surprisingly run against uncommitted and
    rolled-back records.

    New Rails 8.2 apps (and apps upgrading to `config.load_defaults "8.2"`)
    have `config.active_job.enqueue_after_transaction_commit = true` by default.
    Uncomment the setting in `config/initializers/new_framework_defaults_8_2.rb`
    to opt in.

    *mugitti9*

*   Un-deprecate the global `config.active_job.enqueue_after_transaction_commit`
    toggle for app-wide overrides. It was deprecated in Rails 8.0 (when the
    symbol values were removed) and made non-functional in 8.1. It now works
    as a boolean config again.

    *Jeremy Daer*

*   Deprecate built-in `sneakers` adapter.

    *Dino Maric*

*   Fix using custom serializers with `ActiveJob::Arguments.serialize` when
    `ActiveJob::Base` hasn't been loaded.

    *Hartley McGuire*

Please check [8-1-stable](https://github.com/rails/rails/blob/8-1-stable/activejob/CHANGELOG.md) for previous changes.
