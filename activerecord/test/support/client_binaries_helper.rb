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

    # mysqldump from MySQL 8.0 to 9.3 queries information_schema tables that
    # MariaDB does not have. Returns the flags that let it dump a MariaDB
    # database, or nil when no flag does.
    def mysqldump_flags_for_mariadb
      command = ActiveRecord::ConnectionAdapters::AbstractAdapter.find_cmd(%w[mariadb-dump mysqldump])
      return [] unless command && File.basename(command, ".*") == "mysqldump"

      version, status = Open3.capture2(command, "--no-defaults", "--version", err: File::NULL)
      return [] unless status.success?

      case version
      when /\bVer (?:8\.\d+|9\.[01])\./ then ["--column-statistics=0"]
      when /\bVer 9\.[23]\./ then nil
      else []
      end
    end

    def put_on_path(*commands)
      commands.each do |command|
        path = client_path(command)
        File.write(path, "#!/bin/sh\n")
        File.chmod(0755, path)
      end
    end
end
