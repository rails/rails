# frozen_string_literal: true

require "stringio"
require_relative "../dummy/config/application"

root, mode = ARGV.shift(2)

Dummy::Application.initializer "parallel_disk_services.configure", before: "active_storage.services" do |app|
  config = app.config.active_storage
  config.service_configurations = {
    "local" => { "service" => "Disk", "root" => File.join(root, "local") },
    "named" => { "service" => "Disk", "root" => File.join(root, "named") },
    "mirror" => { "service" => "Mirror", "primary" => "local", "mirrors" => ["named"] }
  }
end

Rails.application.initialize!
require "active_support/test_case"
require "active_support/testing/autorun"

case mode
when "preloaded"
  registry = ActiveStorage::Blob.services
  disk = registry.fetch(:local)
  mirror = registry.fetch(:mirror)
  default = registry.fetch(:named)
  ActiveStorage::Blob.service = default
when "lazy"
  abort "Blob was loaded before the fork" unless ActiveStorage.autoload?(:Blob)
end

class ParallelDiskServicesTest < ActiveSupport::TestCase
  parallelize(workers: 2, threshold: 0)
end

2.times do |i|
  ParallelDiskServicesTest.test("disk services in worker #{i}") do
    worker_directory = "worker-#{parallel_worker_id}"
    services = ActiveStorage::Blob.services
    case mode
    when "lazy"
      service = services.fetch(:local)
      assert_equal File.join(root, "local", worker_directory), service.root
      content = "worker #{parallel_worker_id}"
      service.upload("same-key", StringIO.new(content))
      assert_equal content, service.download("same-key")
    when "preloaded"
      assert_same registry, services
      assert_same default, ActiveStorage::Blob.service
      assert_same disk, services.fetch(:local)
      assert_same mirror, services.fetch(:mirror)
      assert_equal File.join(root, "local", worker_directory), disk.root
      assert_equal File.join(root, "named", worker_directory), default.root
      assert_equal disk.root, mirror.primary.root
      assert_equal default.root, mirror.mirrors.first.root
    end
  end
end
