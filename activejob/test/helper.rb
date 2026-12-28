# frozen_string_literal: true

require_relative "../../tools/strict_warnings"
require "active_job"
require "support/job_buffer"
require "active_support/core_ext/object/with"

GlobalID.app = "aj"

@adapter = ENV["AJ_ADAPTER"] ||= "inline"
puts "Using #{@adapter}"

if ENV["AJ_INTEGRATION_TESTS"]
  require "support/integration/helper"
else
  ActiveJob::Base.logger = Logger.new(nil)
  require "adapters/#{@adapter}"
end

require "active_support/testing/autorun"

def adapter_is?(*adapter_class_symbols)
  adapter_class_symbols.map(&:to_s).include? ActiveJob::Base.queue_adapter_name
end

require_relative "../../tools/test_common"

ActiveJob::Base.include(ActiveJob::EnqueueAfterTransactionCommit)
ActiveSupport.error_reporter.add_middleware(ActiveJob::ErrorContext)
