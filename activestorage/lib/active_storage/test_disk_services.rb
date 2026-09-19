# frozen_string_literal: true

require "active_support/testing/parallelization"

module ActiveStorage
  module TestDiskServices # :nodoc:
    ActiveSupport::Testing::Parallelization.after_fork_hook do |worker|
      ActiveSupport.on_load(:active_storage_blob, run_once: true) do
        ActiveStorage::TestDiskServices.isolate(worker)
      end
    end

    def self.isolate(worker)
      config = Rails.configuration.active_storage
      configurations = config.service_configurations.with_indifferent_access

      configurations.each_value do |service_config|
        next unless service_config[:service].to_s.camelize == "Disk" && service_config[:root].present?

        service_config[:root] = "#{service_config[:root]}_#{worker}"
      end

      config.service_configurations = configurations
      ActiveStorage::Blob.services = ActiveStorage::Service::Registry.new(configurations)

      if config_choice = config.service
        ActiveStorage::Blob.service = ActiveStorage::Blob.services.fetch(config_choice)
      end
    end
  end
end
