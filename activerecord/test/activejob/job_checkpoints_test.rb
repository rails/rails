# frozen_string_literal: true

require "activejob/helper"
require "active_job/continuable"
require "active_record/railties/job_checkpoints"

class JobCheckpointTest < ActiveSupport::TestCase
  class CheckpointInTransactionJob < ActiveJob::Base
    include ActiveJob::Continuable
    include ActiveRecord::Railties::JobCheckpoints

    def perform(*)
      step :checkpoint_in_transaction do |step|
        ActiveRecord::Base.transaction do
          step.checkpoint!
        end
      end
    end
  end

  class CheckpointOutsideTransactionJob < ActiveJob::Base
    include ActiveJob::Continuable
    include ActiveRecord::Railties::JobCheckpoints

    def perform(*)
      step :checkpoint_outside_transaction do |step|
        ActiveRecord::Base.transaction do
        end
        step.checkpoint!
      end
    end
  end

  class CheckpointAfterRollbackErrorJob < ActiveJob::Base
    include ActiveJob::Continuable
    include ActiveRecord::Railties::JobCheckpoints

    def perform(*)
      step :checkpoint_after_rollback_error do |step|
        ActiveRecord::Base.transaction do
          ActiveRecord::Base.lease_connection.send(:with_raw_connection) do |raw_connection|
            raw_connection.query("ROLLBACK")
            raise ActiveRecord::Deadlocked, "made-up deadlock"
          end
        rescue ActiveRecord::Deadlocked
          step.checkpoint!
        end
      end
    end
  end

  test "checkpoints in transactions raise" do
    exception = assert_raises { CheckpointInTransactionJob.perform_now }
    assert_equal "Cannot checkpoint job with open transactions", exception.message
  end

  if ActiveRecord::Base.lease_connection.savepoint_errors_invalidate_transactions?
    test "checkpoints in a transaction the database rolled back raise" do
      exception = assert_raises(ActiveJob::Continuation::CheckpointError) { CheckpointAfterRollbackErrorJob.perform_now }
      assert_equal "Cannot checkpoint job with open transactions", exception.message
    end
  end

  test "checkpoints outside transactions complete" do
    assert_nothing_raised { CheckpointOutsideTransactionJob.perform_now }
  end
end
