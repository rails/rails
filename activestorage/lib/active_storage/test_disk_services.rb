# frozen_string_literal: true

require "active_support/testing/parallelization"

module ActiveStorage
  module TestDiskServices # :nodoc:
    class << self
      attr_reader :worker_directory
    end

    ActiveSupport::Testing::Parallelization.after_fork_hook do |worker|
      require "active_storage/service/disk_service"

      @worker_directory = "worker-#{worker}"
      Service::DiskService.prepend(self)
    end

    def root
      @worker_root_overridden ? super : File.join(super, TestDiskServices.worker_directory)
    end

    # Respect an explicit override in a worker, including existing parallelize_setup hooks.
    def root=(path)
      @worker_root_overridden = true
      super
    end
  end
end
