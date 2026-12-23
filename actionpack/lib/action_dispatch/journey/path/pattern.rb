# frozen_string_literal: true

module ActionDispatch
  module Journey # :nodoc:
    module Path # :nodoc:
      class Pattern # :nodoc:
        REGEXP_CACHE = {} # rubocop:disable Style/MutableConstant

        class << self
          def dedup_regexp(regexp)
            REGEXP_CACHE[regexp.source] ||= regexp
          end

          # Compiles +source+ unless that has been done before, e.g. for a route with
          # the same path and another verb.
          def compile_regexp(source)
            REGEXP_CACHE[source] ||= /#{source}/
          end

          # The pattern for +ast+, shared by successive routes with the same path,
          # requirements and anchoring.
          def for(ast, requirements, separators, anchored)
            if pattern = ast.pattern
              return pattern if pattern.requirements == requirements && pattern.anchored == anchored
              ast = Ast.parse(ast.path, ast.formatted)
            end

            ast.requirements = requirements
            ast.pattern = new(ast, requirements, separators, anchored)
          end
        end

        attr_reader :names, :requirements, :anchored

        def initialize(ast, requirements, separators, anchored)
          @ast          = ast
          @path         = ast.path
          @requirements = requirements
          @separators   = separators
          @anchored     = anchored

          @names          = ast.names
          @required_names = nil
          @parts          = nil
          @required_parts = nil
          @re             = nil
          @offsets        = nil
          @formatter      = nil
        end

        # The nodes are only needed to define and match routes, so they aren't
        # kept once that is done. They're parsed again if anyone asks for them.
        def ast
          @ast || begin
            ast = Ast.parse(@path, nil)
            ast.requirements = @requirements
            @ast = ast unless frozen?
            ast
          end
        end

        def spec
          ast.root
        end

        def formatter
          @formatter ||= Visitors::FormatBuilder.new.accept(spec)
        end

        def eager_load!
          return if frozen?

          parts
          required_parts
          requirements_for_missing_keys_check
          offsets
          to_regexp
          formatter
          @ast = nil if @path
        end

        def freeze
          eager_load!

          super
        end

        def requirements_anchored?
          # each required param must not be surrounded by a literal, otherwise it isn't
          # simple to chunk-match the url piecemeal
          terminals = ast.terminals

          terminals.each_with_index { |s, index|
            next if index < 1
            next unless s.literal? || s.symbol?

            back = terminals[index - 1]
            fwd = terminals[index + 1]

            # we also don't support this yet, constraints must be regexps
            return false if s.symbol? && s.regexp.is_a?(Array)

            return false if back.literal?
            return false if !fwd.nil? && fwd.literal?
          }

          true
        end

        def required_names
          @required_names ||= begin
            optional_names = self.optional_names
            optional_names.empty? ? names : names - optional_names
          end
        end

        def parts
          @parts ||= names.map(&:to_sym)
        end

        def required_parts
          @required_parts ||= required_names.equal?(names) ? parts : required_names.map(&:to_sym)
        end

        def optional_names
          spec.find_all(&:group?).flat_map { |group|
            group.find_all(&:symbol?)
          }.map(&:name).uniq
        end

        class AnchoredRegexp < Journey::Visitors::Visitor # :nodoc:
          def initialize(separator, matchers)
            @separator = separator
            @matchers  = matchers
            @separator_re = "([^#{separator}]+)"
            super()
          end

          def accept(node)
            Pattern.compile_regexp("\\A#{visit node}\\Z")
          end

          def visit_CAT(node)
            "#{visit(node.left)}#{visit(node.right)}"
          end

          def visit_SYMBOL(node)
            node = node.to_sym

            return @separator_re unless @matchers.key?(node)

            re = @matchers[node]
            "(#{Regexp.union(re)})"
          end

          def visit_GROUP(node)
            "(?:#{visit node.left})?"
          end

          def visit_LITERAL(node)
            Regexp.escape(node.left)
          end
          alias :visit_DOT :visit_LITERAL

          def visit_SLASH(node)
            node.left
          end

          def visit_STAR(node)
            re = @matchers[node.left.to_sym]
            re ? "(#{re})" : "(.+)"
          end

          def visit_OR(node)
            children = node.children.map { |n| visit n }
            "(?:#{children.join(?|)})"
          end
        end

        class UnanchoredRegexp < AnchoredRegexp # :nodoc:
          def accept(node)
            path = visit node
            path == "/" ? %r{\A/} : Pattern.compile_regexp("\\A#{path}(?:\\b|\\Z|/)")
          end
        end

        class MatchData # :nodoc:
          attr_reader :names

          def initialize(names, offsets, match)
            @names   = names
            @offsets = offsets
            @match   = match
          end

          def captures
            Array.new(length - 1) { |i| self[i + 1] }
          end

          def [](x)
            idx = @offsets ? @offsets[x - 1] + x : x
            @match[idx]
          end

          def length
            @offsets ? @offsets.length : @names.length + 1
          end

          def post_match
            @match.post_match
          end

          def to_s
            @match.to_s
          end
        end

        def match(other)
          return unless match = to_regexp.match(other)
          MatchData.new(names, offsets, match)
        end
        alias :=~ :match

        def match?(other)
          to_regexp.match?(other)
        end

        def source
          to_regexp.source
        end

        def to_regexp
          @re ||= regexp_visitor.new(@separators, @requirements).accept spec
        end

        def requirements_for_missing_keys_check
          @requirements_for_missing_keys_check ||= if requirements.empty?
            EMPTY_HASH
          else
            requirements.transform_values do |regex|
              Pattern.dedup_regexp(/\A#{regex}\Z/)
            end
          end
        end

        private
          def regexp_visitor
            @anchored ? AnchoredRegexp : UnanchoredRegexp
          end

          def offsets
            return if @requirements.empty?

            @offsets ||= begin
              offsets = [0]

              spec.find_all(&:symbol?).each do |node|
                node = node.to_sym

                if @requirements.key?(node)
                  re = Pattern.dedup_regexp(/#{Regexp.union(@requirements[node])}|/)
                  offsets.push((re.match("").length - 1) + offsets.last)
                else
                  offsets << offsets.last
                end
              end

              offsets
            end
          end
      end
    end
  end
end
