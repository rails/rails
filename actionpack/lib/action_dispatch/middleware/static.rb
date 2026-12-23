# frozen_string_literal: true

require "rack/utils"
require "active_support/core_ext/enumerable"

module ActionDispatch
  # # Action Dispatch Static
  #
  # This middleware serves static files from disk, if available. If no file is
  # found, it hands off to the main app.
  #
  # In Rails apps, this middleware is configured to serve assets from the
  # `public/` directory.
  #
  # Only GET and HEAD requests are served. POST and other HTTP methods are handed
  # off to the main app.
  #
  # Only files in the root directory are served; path traversal is denied.
  class Static
    def initialize(app, path, index: "index", headers: {})
      @app = app
      @file_handler = FileHandler.new(path, index: index, headers: headers)
    end

    def call(env)
      @file_handler.attempt(env) || @app.call(env)
    end
  end

  # # Action Dispatch FileHandler
  #
  # This endpoint serves static files from disk using `Rack::Files`.
  #
  # URL paths are matched with static files according to expected conventions:
  # `path`, `path`.html, `path`/index.html.
  #
  # Precompressed versions of these files are checked first. Brotli (.br) and gzip
  # (.gz) files are supported. If `path`.br exists, this endpoint returns that
  # file with a `content-encoding: br` header.
  #
  # If no matching file is found, this endpoint responds `404 Not Found`.
  #
  # Pass the `root` directory to search for matching files, an optional `index:
  # "index"` to change the default `path`/index.html, and optional additional
  # response headers.
  class FileHandler
    # `Accept-Encoding` value -> file extension
    PRECOMPRESSED = {
      "br" => ".br",
      "gzip" => ".gz",
      "identity" => nil
    }.freeze

    # `Accept-Encoding` matchers, precomputed to avoid a Regexp allocation
    # per negotiation
    ACCEPTABLE = PRECOMPRESSED.keys.index_with { |encoding| /\b#{encoding}\b/i }.freeze
    private_constant :ACCEPTABLE

    def initialize(root, index: "index", headers: {}, precompressed: %i[ br gzip ], compressible_content_types: /\A(?:text\/|application\/javascript|image\/svg\+xml)/)
      @root = root.chomp("/").b
      @index = index

      @precompressed = Array(precompressed).map(&:to_s) | %w[ identity ]
      @compressible_content_types = compressible_content_types

      @file_server = ::Rack::Files.new(@root, headers)
      @root_listing = nil
    end

    def call(env)
      attempt(env) || @file_server.call(env)
    end

    def attempt(env)
      request_method = env[::Rack::REQUEST_METHOD]

      if request_method == "GET" || request_method == "HEAD"
        if found = find_file(env[::Rack::PATH_INFO], env)
          serve Rack::Request.new(env), *found
        end
      end
    end

    private
      def serve(request, filepath, content_headers)
        original, request.path_info =
          request.path_info, ::Rack::Utils.escape_path(filepath).b

        @file_server.call(request.env).tap do |status, headers, body|
          # Omit content-encoding/type/etc headers for 304 Not Modified
          if status != 304
            headers.update(content_headers)
          end
        end
      ensure
        request.path_info = original
      end

      # Match a URI path to a static file to be served.
      #
      # Used by the `Static` class to negotiate a servable file in the `public/`
      # directory (see Static#call).
      #
      # Checks for `path`, `path`.html, and `path`/index.html files, in that order,
      # including .br and .gzip compressed extensions.
      #
      # If a matching file is found, the path and necessary response headers
      # (Content-Type, Content-Encoding) are returned.
      def find_file(path_info, env)
        each_candidate_filepath(path_info) do |filepath, content_type|
          if response = try_files(filepath, content_type, env)
            return response
          end
        end
      end

      DEFAULT_UTF8_CONTENT_TYPES = [ Mime[:html], Mime[:css] ].freeze
      private_constant :DEFAULT_UTF8_CONTENT_TYPES

      def try_files(filepath, content_type, env)
        headers = { Rack::CONTENT_TYPE => content_type }

        if DEFAULT_UTF8_CONTENT_TYPES.include?(content_type)
          headers[Rack::CONTENT_TYPE] = "#{content_type}; charset=utf-8"
        end

        if compressible? content_type
          try_precompressed_files filepath, headers, env
        elsif file_readable? filepath
          [ filepath, headers ]
        end
      end

      def try_precompressed_files(filepath, headers, env)
        each_precompressed_filepath(filepath) do |content_encoding, precompressed_filepath|
          if file_readable? precompressed_filepath
            # Identity encoding is default, so we skip Accept-Encoding negotiation and
            # needn't set Content-Encoding.
            #
            # Vary header is expected when we've found other available encodings that
            # Accept-Encoding ruled out.
            if content_encoding == "identity"
              return precompressed_filepath, headers
            else
              headers[ActionDispatch::Constants::VARY] = "accept-encoding"

              if accept_encoding(env).any? { |enc, _| ACCEPTABLE[content_encoding].match?(enc) }
                headers[ActionDispatch::Constants::CONTENT_ENCODING] = content_encoding
                return precompressed_filepath, headers
              end
            end
          end
        end
      end

      def accept_encoding(env)
        ::Rack::Utils.q_values(env["HTTP_ACCEPT_ENCODING"])
      end

      def file_readable?(path)
        file_path = File.join(@root, path.b)
        File.file?(file_path) && File.readable?(file_path)
      end

      # Whether the root directory has an entry (file or directory) by this name.
      def root_entry?(name)
        File.exist?("#{@root}/#{name.ascii_only? ? name : name.b}")
      end

      def root_entry_or_precompressed?(name, content_type)
        return true if root_entry?(name)
        return false unless compressible?(content_type)

        @precompressed.any? do |content_encoding|
          precompressed_ext = PRECOMPRESSED.fetch(content_encoding)
          precompressed_ext && root_entry?("#{name}#{precompressed_ext}")
        end
      end

      # The downcased names of the root directory's entries, with and without
      # their extensions: "index.html.gz" gives "index.html.gz", "index.html" and
      # "index". Adding, removing or renaming an entry changes the times in the
      # directory's status, so the names are kept until it changes.
      #
      # Returns nil when the names can't be relied on: on Windows, where the change
      # time is the creation time, when an entry could go by another name than the
      # one listed, and for a few seconds after a change, as another one could
      # leave the same times.
      def root_names
        return if Gem.win_platform? || frozen?

        stat = File.stat(@root)
        status = [stat.dev, stat.ino, stat.mtime, stat.ctime]
        listed_status, names = @root_listing
        return names if status == listed_status
        return if Time.now - [stat.mtime, stat.ctime].max < 2

        entries = Dir.children(@root)
        names = if entries.size <= 1000 && entries.all?(&:ascii_only?)
          entries.each_with_object(Set.new) do |name, set|
            name = name.downcase
            set << name
            set << name while name = name[/.+(?=\.)/m]
          end
        end
        @root_listing = [status, names].freeze
        names
      rescue SystemCallError
        nil
      end

      def compressible?(content_type)
        @compressible_content_types.match?(content_type)
      end

      def each_precompressed_filepath(filepath)
        @precompressed.each do |content_encoding|
          precompressed_ext = PRECOMPRESSED.fetch(content_encoding)
          yield content_encoding, "#{filepath}#{precompressed_ext}"
        end

        nil
      end

      # Paths that are already clean and have no extension, like most dynamic routes.
      PLAIN_PATH = %r{\A(?:/[\w-]+)+/?\z}
      private_constant :PLAIN_PATH

      def each_candidate_filepath(path_info)
        if PLAIN_PATH.match?(path_info)
          path, ext, content_type = path_info.chomp("/"), "", nil
        else
          return unless path = clean_path(path_info)

          ext = ::File.extname(path)
          content_type = ::Rack::Mime.mime_type(ext, nil)
        end

        # Most requests are for dynamic routes with nothing like them under the
        # root directory. Probe the path's first segment once before building
        # and stat(2)ing each candidate: when "/users" doesn't exist, neither
        # can "/users/1", "/users/1.html", or "/users/1/index.html".
        root = path == "/"
        slash = path.index("/", 1)
        top_level = slash ? path[1...slash] : path[1..]

        # Skip probing for a top-level name, with and without extensions, when the
        # root has no entry like it.
        if !slash && (names = root_names)
          name = root ? @index : top_level
          return if name.ascii_only? && !name.include?("/") && !names.include?(name.downcase)
        end

        path_content_type = content_type || "text/plain"
        top_level_exists = !root && (slash ? root_entry?(top_level) : root_entry_or_precompressed?(top_level, path_content_type))
        yield path, path_content_type if top_level_exists

        # Tack on .html and /index.html only for paths that don't have an explicit,
        # resolvable file extension. No need to check for foo.js.html and
        # foo.js/index.html.
        unless content_type
          default_ext = ::ActionController::Base.default_static_extension
          if ext != default_ext
            default_content_type = ::Rack::Mime.mime_type(default_ext, "text/plain")

            # A top-level "/foo" may be served by "foo.html" rather than by an
            # entry named "foo", so probe for that name instead.
            if slash ? top_level_exists : root_entry_or_precompressed?("#{top_level}#{default_ext}", default_content_type)
              yield "#{path}#{default_ext}", default_content_type
            end

            if root
              yield "/#{@index}#{default_ext}", default_content_type if root_entry_or_precompressed?("#{@index}#{default_ext}", default_content_type)
            elsif top_level_exists
              yield "#{path}/#{@index}#{default_ext}", default_content_type
            end
          end
        end

        nil
      end

      def clean_path(path_info)
        path = ::Rack::Utils.unescape_path path_info.chomp("/")
        if ::Rack::Utils.valid_path? path
          ::Rack::Utils.clean_path_info path
        end
      end
  end
end
