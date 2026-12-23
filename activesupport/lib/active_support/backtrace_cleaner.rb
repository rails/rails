# frozen_string_literal: true

module ActiveSupport
  # Backtrace Cleaner
  # =================
  #
  # Backtraces often include many lines that are not relevant for the context
  # under review. This makes it hard to find the signal amongst the backtrace
  # noise, and adds debugging time. With a BacktraceCleaner, filters and
  # silencers are used to remove the noisy lines, so that only the most relevant
  # lines remain.
  #
  # Filters are used to modify lines of data, while silencers are used to remove
  # lines entirely. The typical filter use case is to remove lengthy path
  # information from the start of each line, and view file paths relevant to the
  # app directory instead of the file system root. The typical silencer use case
  # is to exclude the output of a noisy library from the backtrace, so that you
  # can focus on the rest.
  #
  # ```
  # bc = ActiveSupport::BacktraceCleaner.new
  # root = "#{Rails.root}/"
  # bc.add_filter   { |line| line.delete_prefix(root) } # strip the Rails.root prefix
  # bc.add_silencer { |line| /puma|rubygems/.match?(line) } # skip any lines from puma or rubygems
  # bc.clean(exception.backtrace) # perform the cleanup
  # ```
  #
  # To reconfigure an existing BacktraceCleaner (like the default one in \Rails)
  # and show as much data as possible, you can always call
  # BacktraceCleaner#remove_silencers!, which will restore the
  # backtrace to a pristine state. If you need to reconfigure an existing
  # BacktraceCleaner so that it does not filter or modify the paths of any lines
  # of the backtrace, you can call BacktraceCleaner#remove_filters!
  # These two methods will give you a completely untouched backtrace.
  #
  # Inspired by the Quiet Backtrace gem by thoughtbot.
  class BacktraceCleaner
    #: () -> void
    def initialize
      @filters, @silencers = [], []
      add_core_silencer
      add_gem_filter
      add_gem_silencer
      add_stdlib_silencer
      remember_silenced_paths
    end

    # Returns the backtrace after all filters and silencers have been run
    # against it. Filters run first, then silencers.
    def clean(backtrace, kind = :silent)
      filtered = filter_backtrace(backtrace)

      case kind
      when :silent
        silence(filtered)
      when :noise
        noise(filtered)
      else
        filtered
      end
    end
    alias :filter :clean

    # Given an array of Thread::Backtrace::Location objects, returns an array
    # with the clean ones:
    #
    # ```
    # clean_locations = backtrace_cleaner.clean_locations(caller_locations)
    # ```
    #
    # Filters and silencers receive strings as usual. However, the `path`
    # attributes of the locations in the returned array are the original,
    # unfiltered ones, since locations are immutable.
    def clean_locations(locations, kind = :silent)
      locations.select { |location| clean_frame(location, kind) }
    end

    # Returns the frame with all filters applied.
    # returns `nil` if the frame was silenced.
    def clean_frame(frame, kind = :silent)
      if kind == :silent && Thread::Backtrace::Location === frame && silenced_path?(frame.path)
        return
      end

      frame = frame.to_s
      @filters.each do |f|
        frame = f.call(frame.to_s)
      end

      case kind
      when :silent
        frame unless @silencers.any? { |s| s.call(frame) }
      when :noise
        frame if @silencers.any? { |s| s.call(frame) }
      else
        frame
      end
    end

    # Thread.each_caller_location does not accept a start in Ruby < 3.4.
    if Thread.method(:each_caller_location).arity == 0
      # Returns the first clean frame of the caller's backtrace, or `nil`.
      #
      # Frames are strings.
      def first_clean_frame(kind = :silent)
        caller_location_skipped = false

        Thread.each_caller_location do |location|
          unless caller_location_skipped
            caller_location_skipped = true
            next
          end

          frame = clean_frame(location, kind)
          return frame if frame
        end
      end

      # Returns the first clean location of the caller's call stack, or `nil`.
      #
      # Locations are Thread::Backtrace::Location objects. Since they are
      # immutable, their `path` attributes are the original ones, but filters
      # are applied internally so silencers can still rely on them.
      def first_clean_location(kind = :silent)
        caller_location_skipped = false

        Thread.each_caller_location do |location|
          unless caller_location_skipped
            caller_location_skipped = true
            next
          end

          return location if clean_frame(location, kind)
        end
      end
    else
      # Returns the first clean frame of the caller's backtrace, or `nil`.
      #
      # Frames are strings.
      def first_clean_frame(kind = :silent)
        Thread.each_caller_location(2) do |location|
          frame = clean_frame(location, kind)
          return frame if frame
        end
      end

      # Returns the first clean location of the caller's call stack, or `nil`.
      #
      # Locations are Thread::Backtrace::Location objects. Since they are
      # immutable, their `path` attributes are the original ones, but filters
      # are applied internally so silencers can still rely on them.
      def first_clean_location(kind = :silent)
        Thread.each_caller_location(2) do |location|
          return location if clean_frame(location, kind)
        end
      end
    end

    # Adds a filter from the block provided. Each line in the backtrace will be
    # mapped against this filter.
    #
    # ```
    # # Will turn "/my/rails/root/app/models/person.rb" into "app/models/person.rb"
    # root = "#{Rails.root}/"
    # backtrace_cleaner.add_filter { |line| line.delete_prefix(root) }
    # ```
    def add_filter(&block)
      @silenced_paths = nil
      @filters << block
    end

    # Adds a silencer from the block provided. If the silencer returns `true`
    # for a given line, it will be excluded from the clean backtrace.
    #
    # ```
    # # Will reject all lines that include the word "puma", like "/gems/puma/server.rb" or "/app/my_puma_server/rb"
    # backtrace_cleaner.add_silencer { |line| /puma/.match?(line) }
    # ```
    def add_silencer(&block)
      @silencers << block
    end

    # Removes all silencers, but leaves in the filters. Useful if your
    # context of debugging suddenly expands as you suspect a bug in one of
    # the libraries you use.
    def remove_silencers!
      @silenced_paths = nil
      @silencers = []
    end

    # Removes all filters, but leaves in the silencers. Useful if you suddenly
    # need to see entire filepaths in the backtrace that you had already
    # filtered out.
    def remove_filters!
      @silenced_paths = nil
      @filters = []
    end

    private
      FORMATTED_GEMS_PATTERN = /\A[^\/]+ \([\w.]+\) /

      def initialize_copy(_other)
        @filters = @filters.dup
        @silencers = @silencers.dup
        @silenced_paths = @silenced_paths.dup
      end

      MAX_SILENCED_PATHS = 10_000
      private_constant :MAX_SILENCED_PATHS

      # Building the line of a location is slow, and most of them are in a gem or
      # in the framework. The current filters and silencers must only look at how
      # a line begins, so that all lines of a file they silence are silenced. More
      # silencers may be added, but a new filter could change the result.
      def remember_silenced_paths
        @path_silencers = @silencers.dup
        @silenced_paths = {}
      end

      def silenced_path?(path)
        return false unless silenced_paths = @silenced_paths

        silenced = silenced_paths[path]
        return silenced unless silenced.nil?
        return false if path.nil? || silenced_paths.frozen?

        line = @filters.inject("#{path}:") { |filtered, filter| filter.call(filtered) }

        silenced_paths.clear if silenced_paths.size >= MAX_SILENCED_PATHS
        silenced_paths[path] = @path_silencers.any? { |silencer| silencer.call(line) }
      end

      def add_gem_filter
        gems_paths = (Gem.path | [Gem.default_dir]).map { |p| Regexp.escape(p) }
        return if gems_paths.empty?

        gems_regexp = %r{\A(#{gems_paths.join('|')})/(bundler/)?gems/([^/]+)-([\w.]+)/(.*)}
        gems_result = '\3 (\4) \5'
        add_filter(&Ractors.shareable_proc  { |line| line.sub(gems_regexp, gems_result) })
      end

      def add_core_silencer
        add_silencer(&Ractors.shareable_proc { |line| line.include?("<internal:") })
      end

      def add_gem_silencer
        add_silencer(&Ractors.shareable_proc  { |line| FORMATTED_GEMS_PATTERN.match?(line) })
      end

      def add_stdlib_silencer
        rubylibdir = -RbConfig::CONFIG["rubylibdir"]
        add_silencer(&Ractors.shareable_proc { |line| line.start_with?(rubylibdir) })
      end

      def filter_backtrace(backtrace)
        @filters.each do |f|
          backtrace = backtrace.map { |line| f.call(line.to_s) }
        end

        backtrace
      end

      def silence(backtrace)
        @silencers.each do |s|
          backtrace = backtrace.reject { |line| s.call(line.to_s) }
        end

        backtrace
      end

      def noise(backtrace)
        backtrace.select do |line|
          @silencers.any? do |s|
            s.call(line.to_s)
          end
        end
      end
  end
end
