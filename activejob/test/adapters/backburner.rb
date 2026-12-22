# frozen_string_literal: true

ActiveJob::Base.queue_adapter = :backburner

require "support/backburner/inline"
