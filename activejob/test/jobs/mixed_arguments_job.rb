# frozen_string_literal: true

require_relative "../support/job_buffer"

class MixedArgumentsJob < ActiveJob::Base
  def perform(positional, keyword: nil)
    JobBuffer.add([positional, keyword])
  end
end
