# frozen_string_literal: true

module ActionDispatch
  # :stopdoc:
  module Journey
    EMPTY_HASH = {}.freeze

    ARRAY_CACHE = {} # rubocop:disable Style/MutableConstant

    def self.dedup_array(array)
      ARRAY_CACHE[array] ||= array.freeze
    end

    class Route
      attr_reader :app, :path, :defaults, :name, :precedence, :constraints,
                  :internal, :scope_options, :ast, :source_location

      alias :conditions :constraints

      module VerbMatchers
        VERBS = %w{ DELETE GET HEAD OPTIONS LINK PATCH POST PUT QUERY TRACE UNLINK }.freeze
        class DELETE
          def self.verb = "DELETE"
          def self.call(req) = req.delete?
        end

        class GET
          def self.verb = "GET"
          def self.call(req) = req.get?
        end

        class HEAD
          def self.verb = "HEAD"
          def self.call(req) = req.head?
        end

        class OPTIONS
          def self.verb = "OPTIONS"
          def self.call(req) = req.options?
        end

        class LINK
          def self.verb = "LINK"
          def self.call(req) = req.link?
        end

        class PATCH
          def self.verb = "PATCH"
          def self.call(req) = req.patch?
        end

        class POST
          def self.verb = "POST"
          def self.call(req) = req.post?
        end

        class PUT
          def self.verb = "PUT"
          def self.call(req) = req.put?
        end

        class QUERY
          def self.verb = "QUERY"
          def self.call(req) = req.query?
        end

        class TRACE
          def self.verb = "TRACE"
          def self.call(req) = req.trace?
        end

        class UNLINK
          def self.verb = "UNLINK"
          def self.call(req) = req.unlink?
        end

        class Unknown
          attr_reader :verb

          def initialize(verb)
            @verb = verb
          end

          def call(request); @verb == request.request_method; end
        end

        class All
          def self.call(_); true; end
          def self.verb; ""; end
        end

        class Or
          attr_reader :verb

          def initialize(verbs)
            @verbs = verbs
            @verb = @verbs.map(&:verb).join("|")
          end

          def call(req)
            @verbs.any? { |v| v.call req }
          end
        end

        VERB_TO_CLASS = VERBS.each_with_object(all: All) do |verb, hash|
          klass = const_get verb
          hash[verb]                 = klass
          hash[verb.downcase]        = klass
          hash[verb.downcase.to_sym] = klass
        end

        VERB_TO_CLASS.default_proc = proc do |_, verb|
          VerbMatchers::Unknown.new verb.to_s.dasherize.upcase
        end

        def self.for(verbs)
          if verbs.any? { |v| VERB_TO_CLASS[v] == All }
            All
          elsif verbs.one?
            VERB_TO_CLASS[verbs.first]
          else
            Or.new(verbs.map { |v| VERB_TO_CLASS[v] })
          end
        end
      end

      ##
      # +path+ is a path constraint.
      # `constraints` is a hash of constraints to be applied to this route.
      def initialize(name:, app: nil, path:, constraints: {}, required_defaults: [], defaults: {}, via: nil, precedence: 0, scope_options: {}, internal: false, source_location: nil)
        @name        = name
        @app         = app
        @path        = path

        @request_method_match = via && VerbMatchers.for(via)
        @constraints = constraints
        @defaults    = defaults
        @required_defaults = nil
        @_required_defaults = Journey.dedup_array(required_defaults)
        @required_parts    = nil
        @parts             = nil
        @precedence        = precedence
        @path_formatter    = @path.build_formatter
        @scope_options     = scope_options
        @internal          = internal
        @source_location   = source_location

        @ast = @path.ast.root
        @path.ast.route = self
      end

      def eager_load!
        path.eager_load!
        parts
        required_parts
        required_defaults
        nil
      end

      def freeze
        eager_load!

        super
      end

      # Needed for `bin/rails routes`. Picks up succinctly defined requirements for a
      # route, for example route
      #
      #     get 'photo/:id', :controller => 'photos', :action => 'show',
      #       :id => /[A-Z]\d{5}/
      #
      # will have {:controller=>"photos", :action=>"show", :[id=>/](A-Z){5}/} as
      # requirements.
      def requirements
        @defaults.merge(path.requirements).delete_if { |_, v|
          /.+?/m == v
        }
      end

      def segments
        path.names
      end

      def score(supplied_keys)
        path.required_names.each do |k|
          return -1 unless supplied_keys.include?(k)
        end

        (required_defaults.length * 2) + path.names.count { |k| supplied_keys.include?(k) }
      end

      def parts
        @parts ||= Journey.dedup_array(segments.map(&:to_sym))
      end
      alias :segment_keys :parts

      def format(path_options)
        @path_formatter.evaluate path_options
      end

      def required_parts
        @required_parts ||= Journey.dedup_array(path.required_names.map(&:to_sym))
      end

      def required_default?(key)
        @_required_defaults.include?(key)
      end

      def required_defaults
        @required_defaults ||= begin
          required = @defaults.reject { |k, _| parts.include?(k) || !required_default?(k) }
          required.size == @defaults.size ? @defaults : required
        end
      end

      def glob?
        path.ast.glob?
      end

      def dispatcher?
        @app.dispatcher?
      end

      def matches?(request)
        @request_method_match.call(request) && (
          constraints.empty? ||
          constraints.all? { |method, value|
            case value
            when Regexp, String
              value === request.send(method).to_s
            when Array
              value.include?(request.send(method))
            when TrueClass
              request.send(method).present?
            when FalseClass
              request.send(method).blank?
            else
              value === request.send(method)
            end
          }
        )
      end

      def ip
        constraints[:ip] || //
      end

      def requires_matching_verb?
        @request_method_match != VerbMatchers::All
      end

      def verb
        @request_method_match.verb
      end
    end
  end
  # :startdoc:
end
