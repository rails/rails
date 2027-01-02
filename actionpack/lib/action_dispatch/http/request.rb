# frozen_string_literal: true

require "stringio"

require "concurrent/map"
require "active_support/inflector"
require "active_support/core_ext/enumerable"
require "action_dispatch/http/headers"
require "action_controller/metal/exceptions"
require "rack/request"
require "rack/multipart"
require "action_dispatch/http/cache"
require "action_dispatch/http/mime_negotiation"
require "action_dispatch/http/parameters"
require "action_dispatch/http/filter_parameters"
require "action_dispatch/http/upload"
require "action_dispatch/http/url"
require "active_support/core_ext/array/conversions"

module ActionDispatch
  class Request
    include Rack::Request::Helpers
    include ActionDispatch::Http::Cache::Request
    include ActionDispatch::Http::MimeNegotiation
    include ActionDispatch::Http::Parameters
    include ActionDispatch::Http::FilterParameters
    include ActionDispatch::Http::URL
    include ActionDispatch::ContentSecurityPolicy::Request
    include Rack::Request::Env

    LOCALHOST = Regexp.union([/^127\.\d{1,3}\.\d{1,3}\.\d{1,3}$/, /^::1$/, /^0:0:0:0:0:0:0:1(%.*)?$/]).freeze

    # Environment keys displayed on exception pages.
    ENV_METHODS = %w[ AUTH_TYPE GATEWAY_INTERFACE
        PATH_TRANSLATED REMOTE_HOST
        REMOTE_IDENT REMOTE_USER REMOTE_ADDR
        SERVER_NAME SERVER_PROTOCOL
        ORIGINAL_SCRIPT_NAME

        HTTP_ACCEPT HTTP_ACCEPT_CHARSET HTTP_ACCEPT_ENCODING
        HTTP_ACCEPT_LANGUAGE HTTP_CACHE_CONTROL HTTP_FROM
        HTTP_NEGOTIATE HTTP_PRAGMA HTTP_CLIENT_IP
        HTTP_X_FORWARDED_FOR HTTP_ORIGIN HTTP_VERSION
        HTTP_X_CSRF_TOKEN HTTP_X_REQUEST_ID HTTP_X_FORWARDED_HOST
        ].freeze

    def auth_type
      get_header "AUTH_TYPE"
    end

    def gateway_interface
      get_header "GATEWAY_INTERFACE"
    end

    def path_translated
      get_header "PATH_TRANSLATED"
    end

    def remote_host
      get_header "REMOTE_HOST"
    end

    def remote_ident
      get_header "REMOTE_IDENT"
    end

    def remote_user
      get_header "REMOTE_USER"
    end

    def remote_addr
      get_header "REMOTE_ADDR"
    end

    def server_name
      get_header "SERVER_NAME"
    end

    def server_protocol
      get_header "SERVER_PROTOCOL"
    end

    def original_script_name
      get_header "ORIGINAL_SCRIPT_NAME"
    end

    def accept
      get_header "HTTP_ACCEPT"
    end

    def accept_charset
      get_header "HTTP_ACCEPT_CHARSET"
    end

    def accept_encoding
      get_header "HTTP_ACCEPT_ENCODING"
    end

    def accept_language
      get_header "HTTP_ACCEPT_LANGUAGE"
    end

    def cache_control
      get_header "HTTP_CACHE_CONTROL"
    end

    def from
      get_header "HTTP_FROM"
    end

    def negotiate
      get_header "HTTP_NEGOTIATE"
    end

    def pragma
      get_header "HTTP_PRAGMA"
    end

    def client_ip
      get_header "HTTP_CLIENT_IP"
    end

    def x_forwarded_for
      get_header "HTTP_X_FORWARDED_FOR"
    end

    def origin
      get_header "HTTP_ORIGIN"
    end

    def version
      get_header "HTTP_VERSION"
    end

    def x_csrf_token
      get_header "HTTP_X_CSRF_TOKEN"
    end

    def x_request_id
      get_header "HTTP_X_REQUEST_ID"
    end

    def x_forwarded_host
      get_header "HTTP_X_FORWARDED_HOST"
    end

    TRANSFER_ENCODING = "HTTP_TRANSFER_ENCODING" # :nodoc:
    REQUEST_PARAMETERS_ERROR = "action_dispatch.request.request_parameters_error" # :nodoc:

    def self.empty
      new({})
    end

    def initialize(env)
      super

      @rack_request        = nil
      @method              = nil
      @request_method      = nil
      @remote_ip           = nil
      @original_fullpath   = nil
      @fullpath            = nil
      @ip                  = nil
      @raw_host_with_port  = nil
      @host                = nil
    end

    # Built lazily: most Request objects are created by middlewares that
    # never need the underlying Rack::Request.
    #
    #: () -> Rack::Request
    def rack_request
      @rack_request ||= Rack::Request.new(env)
    end

    def commit_cookie_jar! # :nodoc:
    end

    def controller_class
      fetch_header("action_dispatch.request.controller_class") do |k|
        set_header k, controller_class_for(path_parameters[:controller])
      end
    end

    def controller_class_for(name)
      unless name
        raise MissingController, "No :controller in path parameters; the request has not been routed to a controller"
      end

      # Controller param => constant name, e.g. "posts" => "PostsController".
      # The param encoding checks make this run several times per request, so
      # the derived name is cached per param. Caching the string rather than
      # the constant keeps it reload-safe: constantize resolves afresh every
      # time. Only names that resolved are cached, so the cache is bounded by
      # the controllers that exist.
      const_names = ActiveSupport::Ractors.store_if_absent(:action_dispatch_controller_const_names) { Concurrent::Map.new }
      unless const_name = const_names[name]
        const_name = "#{name.underscore.camelize}Controller".freeze
        cache_const_name = true
      end

      begin
        controller_class = const_name.constantize
      rescue NameError => error
        if error.missing_name == const_name || const_name.start_with?("#{error.missing_name}::")
          raise MissingController.new(error.message, error.name)
        else
          raise
        end
      end

      const_names[-name] = const_name if cache_const_name
      controller_class
    end

    # Returns true if the request has a header matching the given key parameter.
    #
    #     request.key? :ip_spoofing_check # => true
    #: (String | Symbol) -> bool
    def key?(key)
      has_header? key
    end

    # HTTP methods from [RFC 2616: Hypertext Transfer Protocol -- HTTP/1.1](https://www.ietf.org/rfc/rfc2616.txt)
    RFC2616 = %w(OPTIONS GET HEAD POST PUT DELETE TRACE CONNECT).freeze
    # HTTP methods from [RFC 2518: HTTP Extensions for Distributed Authoring -- WEBDAV](https://www.ietf.org/rfc/rfc2518.txt)
    RFC2518 = %w(PROPFIND PROPPATCH MKCOL COPY MOVE LOCK UNLOCK).freeze
    # HTTP methods from [RFC 3253: Versioning Extensions to WebDAV](https://www.ietf.org/rfc/rfc3253.txt)
    RFC3253 = %w(VERSION-CONTROL REPORT CHECKOUT CHECKIN UNCHECKOUT MKWORKSPACE UPDATE LABEL MERGE BASELINE-CONTROL MKACTIVITY).freeze
    # HTTP methods from [RFC 3648: WebDAV Ordered Collections Protocol](https://www.ietf.org/rfc/rfc3648.txt)
    RFC3648 = %w(ORDERPATCH).freeze
    # HTTP methods from [RFC 3744: WebDAV Access Control Protocol](https://www.ietf.org/rfc/rfc3744.txt)
    RFC3744 = %w(ACL).freeze
    # HTTP methods from [RFC 5323: WebDAV SEARCH](https://www.ietf.org/rfc/rfc5323.txt)
    RFC5323 = %w(SEARCH).freeze
    # HTTP methods from [RFC 4791: Calendaring Extensions to WebDAV](https://www.ietf.org/rfc/rfc4791.txt)
    RFC4791 = %w(MKCALENDAR).freeze
    # HTTP methods from [RFC 5789: PATCH Method for HTTP](https://www.ietf.org/rfc/rfc5789.txt)
    RFC5789 = %w(PATCH).freeze
    # HTTP methods from [RFC 10008: The HTTP QUERY Method](https://www.ietf.org/rfc/rfc10008.txt)
    RFC10008 = %w(QUERY).freeze

    HTTP_METHODS = RFC2616 + RFC2518 + RFC3253 + RFC3648 + RFC3744 + RFC5323 + RFC4791 + RFC5789 + RFC10008

    # Populate the HTTP method lookup cache.
    HTTP_METHOD_LOOKUP = HTTP_METHODS.each.with_object({}) { |method, hash|
      hash[method] = method.downcase.tap { |m| m.tr!("-", "_") }.to_sym
    }.freeze

    alias raw_request_method request_method # :nodoc:

    # Returns the HTTP method that the application should see. In the case where the
    # method was overridden by a middleware (for instance, if a HEAD request was
    # converted to a GET, or if a _method parameter was used to determine the method
    # the application should use), this method returns the overridden value, not the
    # original.
    #
    #: () -> String
    def request_method
      @request_method ||= check_method(super)
    end

    # Returns the URI pattern of the matched route for the request, using the same
    # format as `bin/rails routes`:
    #
    #     request.route_uri_pattern # => "/posts/:id(.:format)"
    #
    #: () -> String?
    def route_uri_pattern
      unless pattern = get_header("action_dispatch.route_uri_pattern")
        route = get_header("action_dispatch.route")
        return if route.nil?
        pattern = route.path.spec.to_s
        set_header("action_dispatch.route_uri_pattern", pattern)
      end
      pattern
    end

    def route=(route) # :nodoc:
      @env["action_dispatch.route"] = route
    end

    def routes # :nodoc:
      get_header("action_dispatch.routes")
    end

    def routes=(routes) # :nodoc:
      set_header("action_dispatch.routes", routes)
    end

    def engine_script_name(_routes) # :nodoc:
      get_header(_routes.env_key)
    end

    def engine_script_name=(name) # :nodoc:
      set_header(routes.env_key, name.dup)
    end

    def request_method=(request_method) # :nodoc:
      if check_method(request_method)
        @request_method = set_header("REQUEST_METHOD", request_method)
      end
    end

    def controller_instance # :nodoc:
      get_header("action_controller.instance")
    end

    def controller_instance=(controller) # :nodoc:
      set_header("action_controller.instance", controller)
    end

    def http_auth_salt
      get_header "action_dispatch.http_auth_salt"
    end

    # Returns a symbol form of the #request_method.
    #
    #: () -> Symbol
    def request_method_symbol
      HTTP_METHOD_LOOKUP[request_method]
    end

    # Checks the HTTP request method (or verb) to see if it was of type `QUERY`.
    # QUERY is a safe and idempotent HTTP method for queries with a request body,
    # defined in [RFC 10008: The HTTP QUERY Method](https://www.ietf.org/rfc/rfc10008.txt).
    #
    #: () -> bool
    def query?
      request_method == "QUERY"
    end

    # Returns the original value of the environment's REQUEST_METHOD, even if it was
    # overridden by middleware. See #request_method for more information.
    #
    # For debugging purposes, when called with arguments this method will fall back
    # to Object#method
    def method(*args, **kwargs)
      if args.empty? && kwargs.empty?
        @method ||= check_method(
          get_header("rack.methodoverride.original_method") ||
          get_header("REQUEST_METHOD")
        )
      else
        super
      end
    end

    # Returns a symbol form of the #method.
    #
    #: () -> Symbol
    def method_symbol
      HTTP_METHOD_LOOKUP[method]
    end

    # Provides access to the request's HTTP headers, for example:
    #
    #     request.headers["Content-Type"] # => "text/plain"
    #: () -> ActionDispatch::Http::Headers
    def headers
      @headers ||= Http::Headers.new(self)
    end

    # Early Hints is an HTTP/2 status code that indicates hints to help a client
    # start making preparations for processing the final response.
    #
    # If the env contains `rack.early_hints` then the server accepts HTTP2 push for
    # link headers.
    #
    # The `send_early_hints` method accepts a hash of links as follows:
    #
    #     send_early_hints("link" => "</style.css>; rel=preload; as=style,</script.js>; rel=preload")
    #
    # If you are using {javascript_include_tag}[rdoc-ref:ActionView::Helpers::AssetTagHelper#javascript_include_tag]
    # or {stylesheet_link_tag}[rdoc-ref:ActionView::Helpers::AssetTagHelper#stylesheet_link_tag]
    # the Early Hints headers are included by default if supported.
    #
    #: (Hash[String, String]) -> void
    def send_early_hints(links)
      env["rack.early_hints"]&.call(links)
    end

    # Returns a `String` with the last requested path including their params.
    #
    #     # get '/foo'
    #     request.original_fullpath # => '/foo'
    #
    #     # get '/foo?bar'
    #     request.original_fullpath # => '/foo?bar'
    #: () -> String
    def original_fullpath
      @original_fullpath ||= (get_header("ORIGINAL_FULLPATH") || fullpath)
    end

    # Returns the `String` full path including params of the last URL requested.
    #
    #     # get "/articles"
    #     request.fullpath # => "/articles"
    #
    #     # get "/articles?page=2"
    #     request.fullpath # => "/articles?page=2"
    #: () -> String
    def fullpath
      @fullpath ||= super
    end

    # Returns the original request URL as a `String`.
    #
    #     # get "/articles?page=2"
    #     request.original_url # => "http://www.example.com/articles?page=2"
    #: () -> String
    def original_url
      base_url + original_fullpath
    end

    # The `String` MIME type of the request.
    #
    #     # post "/articles", params: { title: "Rails" }
    #     request.media_type # => "application/x-www-form-urlencoded"
    #: () -> String?
    def media_type
      content_mime_type&.to_s
    end

    # Returns the content length of the request as an integer.
    #: () -> Integer
    def content_length
      declared_content_length || raw_post.to_s.bytesize
    end

    # Returns `true` if the `X-Requested-With` header contains "XMLHttpRequest"
    # (case-insensitive), which may need to be manually added depending on the
    # choice of JavaScript libraries and frameworks.
    #
    #: () -> bool
    def xml_http_request?
      /XMLHttpRequest/i.match?(get_header("HTTP_X_REQUESTED_WITH"))
    end
    alias :xhr? :xml_http_request?

    # Returns the IP address of client as a `String`.
    #: () -> String?
    def ip
      @ip ||= super
    end

    # Returns the IP address of client as a `String`, usually set by the RemoteIp
    # middleware.
    #: () -> String
    def remote_ip
      @remote_ip ||= (get_header("action_dispatch.remote_ip") || ip).to_s
    end

    def remote_ip=(remote_ip)
      @remote_ip = nil
      set_header "action_dispatch.remote_ip", remote_ip
    end

    ACTION_DISPATCH_REQUEST_ID = "action_dispatch.request_id" # :nodoc:

    # Returns the unique request id, which is based on either the `X-Request-Id`
    # header that can be generated by a firewall, load balancer, or web server, or
    # by the RequestId middleware (which sets the `action_dispatch.request_id`
    # environment variable).
    #
    # This unique ID is useful for tracing a request from end-to-end as part of
    # logging or debugging. This relies on the Rack variable set by the
    # ActionDispatch::RequestId middleware.
    #: () -> String?
    def request_id
      get_header ACTION_DISPATCH_REQUEST_ID
    end

    def request_id=(id) # :nodoc:
      set_header ACTION_DISPATCH_REQUEST_ID, id
    end

    alias_method :uuid, :request_id

    # Returns the lowercase name of the HTTP server software.
    #
    #: () -> String?
    def server_software
      (get_header("SERVER_SOFTWARE") && /^([a-zA-Z]+)/ =~ get_header("SERVER_SOFTWARE")) ? $1.downcase : nil
    end

    # Read the request body. This is useful for web services that need to work with
    # raw requests directly.
    #
    #: () -> String?
    def raw_post
      unless has_header? "RAW_POST_DATA"
        set_header("RAW_POST_DATA", read_body_stream)
      end
      get_header "RAW_POST_DATA"
    end

    # The request body is an IO input stream. If the RAW_POST_DATA environment
    # variable is already set, wrap it in a StringIO.
    def body
      if raw_post = get_header("RAW_POST_DATA")
        raw_post = (+raw_post).force_encoding(Encoding::BINARY)
        StringIO.new(raw_post)
      else
        body_stream
      end
    end

    # Determine whether the request body contains form-data by checking the request
    # `Content-Type` for one of the media-types: `application/x-www-form-urlencoded`
    # or `multipart/form-data`. The list of form-data media types can be modified
    # through the `FORM_DATA_MEDIA_TYPES` array.
    #
    # A request body is not assumed to contain form-data when no `Content-Type`
    # header is provided and the request_method is POST.
    #
    #: () -> bool
    def form_data?
      FORM_DATA_MEDIA_TYPES.include?(media_type)
    end

    def body_stream # :nodoc:
      get_header("rack.input")
    end

    def reset_session
      session.destroy
      reset_csrf_token
    end

    def session=(session) # :nodoc:
      Http::Session.set self, session
    end

    def session_options=(options)
      Http::Session::Options.set self, options
    end

    # Override Rack's GET method to support indifferent access.
    #
    #: () -> ActiveSupport::HashWithIndifferentAccess
    def GET
      fetch_header("action_dispatch.request.query_parameters") do |k|
        encoding_template = Http::Utils::CustomParamEncoder.action_encoding_template(routed_controller_class, path_parameters[:action])
        rack_query_params = ActionDispatch::ParamBuilder.from_query_string(rack_request.query_string, encoding_template: encoding_template)

        set_header k, rack_query_params
      end
    rescue ActionDispatch::ParamError => e
      raise ActionController::BadRequest.new("Invalid query parameters: #{e.message}")
    end
    alias :query_parameters :GET

    # Override Rack's POST method to support indifferent access.
    #
    #: () -> ActiveSupport::HashWithIndifferentAccess
    def POST
      fetch_header("action_dispatch.request.request_parameters") do
        encoding_template = Http::Utils::CustomParamEncoder.action_encoding_template(routed_controller_class, path_parameters[:action])

        param_list = nil
        pr = parse_formatted_parameters(params_parsers) do
          if param_list = request_parameters_list
            ActionDispatch::ParamBuilder.from_pairs(param_list, encoding_template: encoding_template)
          else
            # We're not using a version of Rack that provides raw form
            # pairs; we must use its hash (and thus post-process it below).
            fallback_request_parameters
          end
        end

        # If the request body was parsed by a custom parser like JSON
        # (and thus the above block was not run), we need to
        # post-process the result hash.
        if param_list.nil?
          pr = ActionDispatch::ParamBuilder.from_hash(pr, encoding_template: encoding_template)
        end

        self.request_parameters = pr
      end
    rescue ActionDispatch::ParamError, EOFError => e
      set_header REQUEST_PARAMETERS_ERROR, true
      raise ActionController::BadRequest.new("Invalid request parameters: #{e.message}")
    end
    alias :request_parameters :POST

    def request_parameters_list
      # We don't use Rack's parse result, but we must call it so Rack
      # can populate the rack.request.* keys we need.
      rack_post = rack_request.POST

      if form_pairs = get_header("rack.request.form_pairs")
        # Multipart
        form_pairs
      elsif form_vars = get_header("rack.request.form_vars")
        # URL-encoded
        ActionDispatch::QueryParser.each_pair(form_vars)
      elsif rack_post && !rack_post.empty?
        # It was multipart, but Rack did not preserve a pair list
        # (probably too old). Flat parameter list is not available.
        nil
      else
        # No request body, or not a format Rack knows
        []
      end
    end

    # Returns the authorization header regardless of whether it was specified
    # directly or through one of the proxy alternatives.
    #
    #: () -> String?
    def authorization
      get_header("HTTP_AUTHORIZATION")   ||
      get_header("X-HTTP_AUTHORIZATION") ||
      get_header("X_HTTP_AUTHORIZATION") ||
      get_header("REDIRECT_X_HTTP_AUTHORIZATION")
    end

    # Returns the bearer token embedded in the authorization header or nil if missing.
    #
    #: () -> String?
    def bearer_token
      authorization.to_s[/\ABearer (.+)\z/i, 1]
    end

    # Returns `true` if the request method is safe per RFC 9110 §9.2.1 (GET, HEAD,
    # OPTIONS, or TRACE) or RFC 10008 (QUERY).
    #
    #: () -> bool
    def safe_method?
      get? || head? || query? || options? || trace?
    end

    # Returns `true` if the request method may modify resources. Inverse of #safe_method?.
    #
    #: () -> bool
    def unsafe_method?
      !safe_method?
    end

    # True if the request came from localhost, 127.0.0.1, or ::1.
    #: () -> bool
    def local?
      LOCALHOST.match?(remote_addr) && LOCALHOST.match?(remote_ip)
    end

    def request_parameters=(params)
      raise if params.nil?
      set_header("action_dispatch.request.request_parameters", params)
    end

    def logger
      get_header("action_dispatch.logger")
    end

    def commit_flash
    end

    def inspect # :nodoc:
      "#<#{self.class.name} #{method} #{original_url.dump} for #{remote_ip}>"
    end

    def reset_csrf_token
      controller_instance.reset_csrf_token(self) if controller_instance.respond_to?(:reset_csrf_token)
    end

    def commit_csrf_token
      controller_instance.commit_csrf_token(self) if controller_instance.respond_to?(:commit_csrf_token)
    end

    private
      # Like `controller_class`, but returns `nil` when the request was not routed
      # to a controller.
      def routed_controller_class
        controller_class if path_parameters[:controller]&.valid_encoding?
      rescue MissingController
        nil
      end

      def check_method(name)
        if name
          HTTP_METHOD_LOOKUP[name] || raise(ActionController::UnknownHttpMethod, "#{name}, accepted HTTP methods are #{HTTP_METHODS.to_sentence(locale: false)}")
        end

        name
      end

      def default_session
        Http::Session.disabled(self)
      end

      def declared_content_length
        if !has_header?(TRANSFER_ENCODING) && length = get_header("CONTENT_LENGTH")
          length.to_i
        elsif get_header("rack.protocol").present?
          # The input of an upgrade request is the connection itself, which has no
          # end to read to.
          0
        end
      end

      def read_body_stream
        if stream = body_stream
          length = declared_content_length
          data = reset_stream(stream) { stream.read(length) }

          # Rack may still have to parse a form from an input that can't rewind.
          if length.nil? && !has_header?("rack.request.form_input")
            set_header("rack.input", StringIO.new(data, "rb"))
          end

          data
        end
      end

      def reset_stream(body_stream)
        if body_stream.respond_to?(:rewind)
          body_stream.rewind

          content = yield

          body_stream.rewind

          content
        else
          yield
        end
      end

      def fallback_request_parameters
        rack_request.POST
      end
  end
end

ActiveSupport.run_load_hooks :action_dispatch_request, ActionDispatch::Request
