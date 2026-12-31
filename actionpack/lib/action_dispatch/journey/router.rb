# frozen_string_literal: true

require "cgi/escape"
require "cgi/util" if RUBY_VERSION < "3.5"
require "rack/body_proxy"
require "action_dispatch/journey/router/utils"
require "action_dispatch/journey/routes"
require "action_dispatch/journey/formatter"
require "action_dispatch/journey/parser"
require "action_dispatch/journey/route"
require "action_dispatch/journey/path/pattern"

module ActionDispatch
  module Journey # :nodoc:
    class Router # :nodoc:
      attr_accessor :routes

      def initialize(routes)
        @routes = routes
      end

      def eager_load!
        # Eagerly trigger the simulator's and the static route map's
        # initialization so they don't happen during a request cycle.
        simulator
        routes.static_exact_map
        nil
      end

      # Closing the body of a passed response can release what a later route still
      # uses, such as uploaded files or the executor's state. So these bodies are
      # closed along with the body of the returned response.
      def serve(req)
        passed_body = nil

        status, headers, body = response = dispatch(req) do |discarded_body|
          if discarded_body.respond_to?(:close)
            previous_body = passed_body
            passed_body = ::Rack::BodyProxy.new(discarded_body) { previous_body&.close }
          end
        end

        # A hijacked connection may never close its body.
        return response if passed_body.nil? || hijacked?(req, status, headers)

        deferred_body, passed_body = passed_body, nil
        [status, headers, ::Rack::BodyProxy.new(body) { deferred_body.close }]
      ensure
        passed_body&.close
      end

      def recognize(req, &block)
        req_params  = req.path_parameters
        path_info   = req.path_info
        script_name = req.script_name

        routes = filter_routes(path_info)

        custom_routes.each { |r|
          routes << r if r.path.match?(path_info)
        }

        if req.head?
          routes = match_head_routes(routes, req)
        else
          routes.select! { |r| r.matches?(req) }
        end

        if routes.size > 1
          routes.sort! do |a, b|
            a.precedence <=> b.precedence
          end
        end

        routes.each do |r|
          match_data = r.path.match(path_info)

          path_parameters = req_params.merge r.defaults

          index = 1
          match_data.names.each do |name|
            if val = match_data[index]
              val = if val.include?("%")
                CGI.unescapeURIComponent(val)
              else
                val
              end
              val.force_encoding(::Encoding::UTF_8)
              path_parameters[name.to_sym] = val
            end
            index += 1
          end

          if r.path.anchored
            yield(r, path_parameters)
          else
            req.script_name = (script_name.to_s + match_data.to_s).chomp("/")
            req.path_info = match_data.post_match
            req.path_info = "/" + req.path_info unless req.path_info.start_with? "/"

            yield(r, path_parameters)

            req.script_name     = script_name
            req.path_info       = path_info
          end

          req.path_parameters = req_params
        end
      end

      private
        def dispatch(req)
          # A static path is certain to match its precomputed route first:
          # dispatch to it without running the full matcher. If its app responds
          # with X-Cascade "pass", fall through to the regular scan, skipping
          # the route that already declined.
          if (route = routes.static_exact_map[req.request_method]&.[](req.path_info))
            req_params = req.path_parameters
            req.path_parameters = req_params.empty? ? route.defaults.dup : req_params.merge(route.defaults)
            req.route = route

            _, headers, body = response = route.app.serve(req)

            return response unless headers[Constants::X_CASCADE] == "pass"

            yield body
            req.path_parameters = req_params
          end

          recognize(req) do |matched_route, parameters|
            next if matched_route.equal?(route)

            req.path_parameters = parameters
            req.route = matched_route

            _, headers, body = response = matched_route.app.serve(req)

            return response unless headers[Constants::X_CASCADE] == "pass"

            yield body
          end

          [404, { Constants::X_CASCADE => "pass" }, ["Not Found"]]
        end

        def hijacked?(req, status, headers)
          req.env["rack.hijack_io"] || status == 101 || headers.key?("rack.hijack")
        end

        def simulator
          routes.simulator
        end

        def custom_routes
          routes.custom_routes
        end

        def filter_routes(path)
          simulator.memos(path) { [] }
        end

        def match_head_routes(routes, req)
          head_routes = routes.select { |r| r.requires_matching_verb? && r.matches?(req) }
          return head_routes unless head_routes.empty?

          begin
            req.request_method = "GET"
            routes.select! { |r| r.matches?(req) }
            routes
          ensure
            req.request_method = "HEAD"
          end
        end
    end
  end
end
