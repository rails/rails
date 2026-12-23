# frozen_string_literal: true

module ActionDispatch
  # :stopdoc:
  module Journey
    class Format
      # A glob's value is escaped as a path, so its slashes are kept. Every other
      # parameter is a bare Symbol, escaped as a segment.
      Glob = Data.define(:name)

      def self.required_path(symbol)
        Glob.new(symbol)
      end

      def self.required_segment(symbol)
        symbol
      end

      def initialize(parts)
        @parts      = join_adjacent_literals(parts).freeze
        @parameters = @parts.filter_map { |part| part.is_a?(Symbol) ? part : (part.name if Glob === part) }
        @parameters = @parameters.empty? ? EMPTY_ARRAY : @parameters.freeze
      end

      def evaluate(hash)
        buffer = +""
        add_to(buffer, hash)
        buffer
      end

      # Appends this format's expansion to +buffer+ - or nothing at all when
      # a parameter is missing, which is how an optional group whose
      # parameter is absent drops out of the generated path. Building into a
      # shared buffer avoids the intermediate arrays and strings a
      # join-based evaluation allocates on every generated URL.
      protected def add_to(buffer, hash)
        return if @parameters.any? { |name| hash[name].nil? }

        @parts.each do |part|
          case part
          when String
            buffer << part
          when Symbol
            buffer << Router::Utils.escape_segment(hash[part])
          when Journey::Format
            part.add_to(buffer, hash)
          else
            buffer << Router::Utils.escape_path(hash[part.name])
          end
        end
      end

      # The parts of a format made of literals and the parameters +names+, each once
      # and in order, optionally followed by the optional format, with every
      # parameter replaced by its index in +names+, counted from the end for a
      # glob. Returns +nil+ for any other format.
      def positional_parts(names)
        parts = @parts.last.equal?(OPTIONAL_FORMAT) ? @parts[0...-1] : @parts
        return if parts.any?(Journey::Format)
        return unless parts.grep_v(String).map { |part| Glob === part ? part.name : part } == names && names.uniq.size == names.size

        parts.map do |part|
          case part
          when String then -part
          when Symbol then names.index(part)
          else names.index(part.name) - names.size
          end
        end.freeze
      end

      private
        # Joins adjacent literals, so "/", "posts", "/" is appended as one "/posts/".
        def join_adjacent_literals(parts)
          parts.each_with_object([]) do |part, joined|
            if String === part && String === joined.last
              joined[-1] = -(joined.last + part)
            else
              joined << part
            end
          end
        end
    end

    # The optional `(.:format)` group most routes end with, shared by all of them.
    Format::OPTIONAL_FORMAT_PARTS = [".", :format].freeze
    Format::OPTIONAL_FORMAT = Format.new(Format::OPTIONAL_FORMAT_PARTS).freeze

    module Visitors # :nodoc:
      class Visitor # :nodoc:
        DISPATCH_CACHE = {} # rubocop:disable Style/MutableConstant

        def accept(node)
          visit(node)
        end

        private
          def visit(node)
            send(DISPATCH_CACHE[node.type], node)
          end

          def binary(node)
            visit(node.left)
            visit(node.right)
          end
          def visit_CAT(n); binary(n); end

          def nary(node)
            node.children.each { |c| visit(c) }
          end
          def visit_OR(n); nary(n); end

          def unary(node)
            visit(node.left)
          end
          def visit_GROUP(n); unary(n); end
          def visit_STAR(n); unary(n); end

          def terminal(node); end
          def visit_LITERAL(n); terminal(n); end
          def visit_SYMBOL(n);  terminal(n); end
          def visit_SLASH(n);   terminal(n); end
          def visit_DOT(n);     terminal(n); end

          private_instance_methods(false).each do |pim|
            next unless pim =~ /^visit_(.*)$/
            DISPATCH_CACHE[$1.to_sym] = pim
          end
      end

      class FunctionalVisitor # :nodoc:
        DISPATCH_CACHE = {} # rubocop:disable Style/MutableConstant

        def accept(node, seed)
          visit(node, seed)
        end

        def visit(node, seed)
          send(DISPATCH_CACHE[node.type], node, seed)
        end

        def binary(node, seed)
          visit(node.right, visit(node.left, seed))
        end
        def visit_CAT(n, seed); binary(n, seed); end

        def nary(node, seed)
          node.children.inject(seed) { |s, c| visit(c, s) }
        end
        def visit_OR(n, seed); nary(n, seed); end

        def unary(node, seed)
          visit(node.left, seed)
        end
        def visit_GROUP(n, seed); unary(n, seed); end
        def visit_STAR(n, seed); unary(n, seed); end

        def terminal(node, seed);   seed; end
        def visit_LITERAL(n, seed); terminal(n, seed); end
        def visit_SYMBOL(n, seed);  terminal(n, seed); end
        def visit_SLASH(n, seed);   terminal(n, seed); end
        def visit_DOT(n, seed);     terminal(n, seed); end

        instance_methods(false).each do |pim|
          next unless pim.start_with?("visit_")
          DISPATCH_CACHE[pim.name.delete_prefix("visit_").to_sym] = pim
        end
      end

      class FormatBuilder # :nodoc:
        def accept(node)
          Journey::Format.new(add_parts(node, []))
        end

        private
          def add_parts(node, parts)
            case node.type
            when :CAT
              add_parts(node.left, parts)
              add_parts(node.right, parts)
            when :SYMBOL
              parts << Journey::Format.required_segment(node.to_sym)
            when :GROUP
              group = add_parts(node.left, [])
              parts << (group == Journey::Format::OPTIONAL_FORMAT_PARTS ? Journey::Format::OPTIONAL_FORMAT : Journey::Format.new(group))
            when :STAR
              parts << Journey::Format.required_path(node.left.to_sym)
            when :OR
              parts.concat(node.children)
            else
              parts << node.left
            end
          end
      end

      class String # :nodoc:
        def accept(node, seed)
          case node.type
          when :DOT
            seed << node.left
          when :LITERAL
            seed << node.left
          when :SYMBOL
            seed << node.left
          when :SLASH
            seed << node.left
          when :CAT
            accept(node.right, accept(node.left, seed))
          when :STAR
            accept(node.left, seed)
          when :OR
            last_child = node.children.last
            node.children.each do |c|
              accept(c, seed)
              seed << "|" unless last_child == c
            end
            seed
          when :GROUP
            accept(node.left, seed << "(") << ")"
          else
            raise "Unknown node type: #{node.type}"
          end
        end

        INSTANCE = new.freeze
      end

      # class String < FunctionalVisitor # :nodoc:
      #   private
      #     def binary(node, seed)
      #       visit(node.right, visit(node.left, seed))
      #     end
      #
      #     def nary(node, seed)
      #       last_child = node.children.last
      #       node.children.inject(seed) { |s, c|
      #         string = visit(c, s)
      #         string << "|" unless last_child == c
      #         string
      #       }
      #     end
      #
      #     def terminal(node, seed)
      #       seed + node.left
      #     end
      #
      #     def visit_GROUP(node, seed)
      #       visit(node.left, seed.dup << "(") << ")"
      #     end
      #
      #     INSTANCE = new
      # end

      class Dot < FunctionalVisitor # :nodoc:
        def initialize
          @nodes = []
          @edges = []
        end

        def accept(node, seed = [[], []])
          super
          nodes, edges = seed
          <<-eodot
  digraph parse_tree {
    size="8,5"
    node [shape = none];
    edge [dir = none];
    #{nodes.join "\n"}
    #{edges.join("\n")}
  }
          eodot
        end

        private
          def binary(node, seed)
            seed.last.concat node.children.map { |c|
              "#{node.object_id} -> #{c.object_id};"
            }
            super
          end

          def nary(node, seed)
            seed.last.concat node.children.map { |c|
              "#{node.object_id} -> #{c.object_id};"
            }
            super
          end

          def unary(node, seed)
            seed.last << "#{node.object_id} -> #{node.left.object_id};"
            super
          end

          def visit_GROUP(node, seed)
            seed.first << "#{node.object_id} [label=\"()\"];"
            super
          end

          def visit_CAT(node, seed)
            seed.first << "#{node.object_id} [label=\"○\"];"
            super
          end

          def visit_STAR(node, seed)
            seed.first << "#{node.object_id} [label=\"*\"];"
            super
          end

          def visit_OR(node, seed)
            seed.first << "#{node.object_id} [label=\"|\"];"
            super
          end

          def terminal(node, seed)
            value = node.left

            seed.first << "#{node.object_id} [label=\"#{value}\"];"
            seed
          end
          INSTANCE = new
      end
    end
  end
  # :startdoc:
end
