# frozen_string_literal: true

require "active_support/core_ext/enumerable"
require "active_support/core_ext/time/calculations"

module ActiveSupport
  # \File Update Checker
  # ====================
  #
  # FileUpdateChecker specifies the API used by \Rails to watch files
  # and control reloading. The API depends on four methods:
  #
  # * `initialize` which expects two parameters and one block as
  #   described below.
  #
  # * `updated?` which returns a boolean if there were updates in
  #   the filesystem or not.
  #
  # * `execute` which executes the given block on initialization
  #   and updates the latest watched files and timestamp.
  #
  # * `execute_if_updated` which just executes the block if it was updated.
  #
  # After initialization, a call to `execute_if_updated` must execute
  # the block only if there was really a change in the filesystem.
  #
  # This class is used by \Rails to reload the I18n framework whenever
  # they are changed upon a new request.
  #
  # ```
  # i18n_reloader = ActiveSupport::FileUpdateChecker.new(paths) do
  #   I18n.reload!
  # end
  #
  # ActiveSupport::Reloader.to_prepare do
  #   i18n_reloader.execute_if_updated
  # end
  # ```
  class FileUpdateChecker
    # A directory that changes twice within the resolution of the file system's
    # clock, 2 seconds at worst, keeps the same time.
    SETTLE_TIME = 2.5
    private_constant :SETTLE_TIME

    # It accepts two parameters on initialization. The first is an array
    # of files and the second is an optional hash of directories. The hash must
    # have directories as keys and the value is an array of extensions to be
    # watched under that directory.
    #
    # This method must also receive a block that will be called once a path
    # changes. The array of files and list of directories cannot be changed
    # after FileUpdateChecker has been initialized.
    def initialize(files, dirs = {}, &block)
      unless block
        raise ArgumentError, "A block is required to initialize a FileUpdateChecker"
      end

      gem_paths = Gem.path
      @files = files.reject { |file| File.expand_path(file).start_with?(*gem_paths) }.freeze

      @globs = compile_glob(dirs)&.reject { |dir| dir.start_with?(*gem_paths) }

      @roots = dirs.map { |dir, _| "#{dir}/" }.reject { |dir| escape(dir).start_with?(*gem_paths) }
      @remember_entries = @globs && @roots.none?(/[*?\[\]{}\\]/)

      @block = block

      @watched    = nil
      @updated_at = nil

      @last_watched   = watched
      @last_update_at = updated_at(@last_watched)
    end

    # Check if any of the entries were updated. If so, the watched and/or
    # updated_at values are cached until the block is executed via `execute`
    # or `execute_if_updated`.
    #
    #: () -> bool
    def updated?
      current_watched = watched
      if @last_watched.size != current_watched.size
        @watched = current_watched
        true
      else
        current_updated_at = updated_at(current_watched)
        if @last_update_at < current_updated_at
          @watched    = current_watched
          @updated_at = current_updated_at
          true
        else
          false
        end
      end
    end

    # Executes the given block and updates the latest watched files and
    # timestamp.
    def execute
      @last_watched   = watched
      @last_update_at = updated_at(@last_watched)
      @block.call
    ensure
      @watched = nil
      @updated_at = nil
    end

    # Execute the block given if updated.
    #
    #: () ?{ () -> void } -> bool
    def execute_if_updated
      if updated?
        yield if block_given?
        execute
        true
      else
        false
      end
    end

    private
      def watched
        @watched || begin
          all = @files.select { |f| File.exist?(f) }
          all.concat(entries) if @globs
          all.tap(&:uniq!)
        end
      end

      # Adding, removing or renaming an entry changes the time of its directory,
      # which is much faster to check than reading the directory again.
      def entries
        # The first call is on boot, and there may never be another one.
        return Dir[*@globs] unless @remember_entries && @last_watched

        entries, states = @remembered_entries
        return entries if states&.all? { |dir, state| state == directory_state(dir) }

        settled_at = Process.clock_gettime(Process::CLOCK_REALTIME) - SETTLE_TIME
        dirs = @roots | Dir[*@roots.map { |root| "#{escape(root)}**/" }]
        states = dirs.index_with { |dir| directory_state(dir) }
        entries = Dir[*@globs]

        existing = states.values.compact
        @remember_entries = existing.all? { |major, *| local_device?(major) }
        @remembered_entries = [entries, states] if existing.all? { |*, ctime| ctime < settled_at }
        entries
      end

      # The ctime changes with the mtime, and can't be set.
      def directory_state(dir)
        stat = File::Stat.new(dir)
        [stat.dev_major, stat.dev_minor, stat.ino, stat.ctime.to_f]
      rescue SystemCallError
        nil
      end

      # Network and shared file systems, which have no block device, may return
      # outdated times.
      def local_device?(major)
        case RUBY_PLATFORM
        when /darwin/ then major == 1
        when /linux/ then major != 0
        end
      end

      def updated_at(paths)
        @updated_at || max_mtime(paths) || Time.at(0)
      end

      # This method returns the maximum mtime of the files in `paths`, or `nil`
      # if the array is empty.
      #
      # Files with a mtime in the future are ignored. Such abnormal situation
      # can happen for example if the user changes the clock by hand. It is
      # healthy to consider this edge case because with mtimes in the future
      # reloading is not triggered.
      def max_mtime(paths)
        time_now = Time.at(0, Process.clock_gettime(Process::CLOCK_REALTIME, :nanosecond), :nanosecond)
        max_mtime = nil

        # Time comparisons are performed with #compare_without_coercion because
        # AS redefines these operators in a way that is much slower and does not
        # bring any benefit in this particular code.
        #
        # Read t1.compare_without_coercion(t2) < 0 as t1 < t2.
        paths.each do |path|
          mtime = File::Stat.new(path).mtime

          next if time_now.compare_without_coercion(mtime) < 0

          if max_mtime.nil? || max_mtime.compare_without_coercion(mtime) < 0
            max_mtime = mtime
          end
        end

        max_mtime
      end

      def compile_glob(hash)
        hash.freeze # Freeze so changes aren't accidentally pushed
        return if hash.empty?

        hash.map do |key, value|
          "#{escape(key)}/**/*#{compile_ext(value)}"
        end
      end

      def escape(key)
        key.gsub(",", '\,')
      end

      def compile_ext(array)
        array = Array(array)
        return if array.empty?
        ".{#{array.join(",")}}"
      end
  end
end
