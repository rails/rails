# frozen_string_literal: true

require "open3"
require "tmpdir"
require "fileutils"

# Points PATH at an empty directory, so that which database client binaries
# are found doesn't depend on what is installed where the tests run.
module ClientBinariesHelper
  private
    def stub_path
      @original_path = ENV["PATH"]
      @stubbed_path = Dir.mktmpdir
      ENV["PATH"] = @stubbed_path
    end

    def restore_path
      return unless @stubbed_path

      ENV["PATH"] = @original_path
      FileUtils.rm_rf(@stubbed_path)
      @stubbed_path = nil
    end

    def client_path(command)
      File.join(@stubbed_path, "#{command}#{RbConfig::CONFIG["EXEEXT"]}")
    end

    def incompatible_mysqldump?
      command = ActiveRecord::ConnectionAdapters::AbstractAdapter.find_cmd(%w[mariadb-dump mysqldump])
      return false unless command && File.basename(command, ".*") == "mysqldump"

      version, status = Open3.capture2(command, "--no-defaults", "--version", err: File::NULL)
      status.success? && version.match?(/\bVer (?:8\.\d+|9\.[0-3])\./)
    end

    # MariaDB's clients verify the server certificate by default since 11.4,
    # which fails against the self-signed certificate of a test server.
    # Returns the flag that skips the verification, decided by the name of
    # the command Rails runs, since MySQL's clients do not have it.
    def mariadb_client_flags(commands)
      command = ActiveRecord::ConnectionAdapters::AbstractAdapter.find_cmd(commands)
      command && File.basename(command, ".*").start_with?("mariadb") ? ["--skip-ssl-verify-server-cert"] : []
    end

    def put_on_path(*commands)
      commands.each do |command|
        path = client_path(command)
        File.write(path, "#!/bin/sh\n")
        File.chmod(0755, path)
      end
    end
end
